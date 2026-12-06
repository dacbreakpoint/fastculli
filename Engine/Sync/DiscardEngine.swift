import Foundation
import GRDB

/// Gives the space back. Deletes the LocalCopies of a Scope and nothing else: the Assets, the
/// Verdicts, the SyncRuns and the log all stay, so the history of what you decided survives.
struct DiscardEngine: Sendable {
    let database: AppDatabase
    let repository: Repository
    let fileStore: FileStore
    let dateSource: DateSource

    enum Outcome: Sendable, Equatable {
        case discarded(bytes: Int, files: Int)
        /// The month still holds decisions that have not reached the server.
        case blocked(pending: Int)
        case nothingToDo
    }

    /// Discard one month. Blocked while it has pending Verdicts: "Push, then discard". A blocked
    /// request is written down on the Scope, and the next successful push finishes it.
    @discardableResult
    func discard(_ month: MonthKey, force: Bool = false) async throws -> Outcome {
        let pending = try await pendingCount(in: month)
        if pending > 0, !force {
            let now = dateSource.now()
            try await database.writer.write { db in
                try db.execute(
                    sql: "UPDATE scope SET discardRequestedAt = COALESCE(discardRequestedAt, ?) WHERE month = ?",
                    arguments: [now, month.string]
                )
            }
            await repository.log(
                .warn,
                "\(month.string): removing previews blocked, \(pending) verdict(s) still to push",
                summary: true
            )
            return .blocked(pending: pending)
        }

        let copies = try await database.writer.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM localCopy c JOIN asset a ON a.id = c.assetId
                    WHERE a.scopeMonth = ? AND c.state <> 'discarded'
                    """,
                arguments: [month.string]
            ) ?? 0
        }
        guard copies > 0 || fileStore.bytes(inMonth: month) > 0 else {
            // Nothing left to remove, so nothing is waiting to be removed either.
            try await settle(month)
            return .nothingToDo
        }

        let runId = try await repository.startRun(kind: .discard)
        let started = dateSource.now()
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE scope SET discardingSince = ? WHERE month = ?",
                arguments: [started, month.string]
            )
        }

        // A crash from here on leaves `discardingSince` set, and the next launch runs this again
        // (`finishInterruptedDiscards`). Deleting files that are already gone is harmless.
        let freed: Int
        do {
            freed = try fileStore.discardMonth(month)
            try await database.writer.write { db in
                try db.execute(
                    sql: """
                        UPDATE localCopy SET state = 'discarded', failed = 0, attempts = 0, updatedAt = ?
                        WHERE assetId IN (SELECT id FROM asset WHERE scopeMonth = ?)
                        """,
                    arguments: [dateSource.now(), month.string]
                )
                // The Scope stays: it is a download intent, and the Assets still point at it.
                try settle(month, in: db)
            }
        } catch {
            try? await giveUp(month, since: started, runId: runId, error: error)
            throw error
        }

        try await repository.finishRun(runId, outcome: .succeeded, done: copies, bytes: freed)
        await repository.log(
            .info,
            "\(month.string): \(copies) preview\(copies == 1 ? "" : "s") removed, \(ByteText.short(freed)) freed; verdicts and log kept",
            runId: runId,
            summary: true
        )
        return .discarded(bytes: freed, files: copies)
    }

    /// Months whose discard was refused because they still held decisions. Called after every
    /// successful push, so a discard the user asked for finishes itself. `only` limits it to the
    /// months the caller may touch now; the others keep their request for the next push.
    @discardableResult
    func discardBlockedScopes(only allowed: Set<MonthKey>? = nil) async throws -> [MonthKey] {
        let requested = try await database.writer.read { db in
            try Scope.filter(Column("discardRequestedAt") != nil).fetchAll(db)
        }
        var discarded: [MonthKey] = []
        for scope in requested {
            guard let month = MonthKey(scope.month), allowed?.contains(month) ?? true else { continue }
            if case .discarded = try await discard(month) {
                discarded.append(month)
            }
        }
        return discarded
    }

    /// Launch: a removal the app died in the middle of runs again. It passed the pending check
    /// when it started, but the month may have been culled since (a stamp left by an older
    /// version, say), so it takes the check again: a month that holds decisions now keeps its
    /// previews and waits for the next push, the way a blocked removal does.
    @discardableResult
    func finishInterruptedDiscards() async throws -> [MonthKey] {
        let interrupted = try await database.writer.read { db in
            try Scope.filter(Column("discardingSince") != nil).fetchAll(db)
        }
        var finished: [MonthKey] = []
        for scope in interrupted {
            guard let month = MonthKey(scope.month) else { continue }
            if case .blocked = try await discard(month) {
                // `discard` wrote the request down; nothing is under way any more.
                try await database.writer.write { db in
                    try db.execute(
                        sql: "UPDATE scope SET discardingSince = NULL WHERE month = ?",
                        arguments: [month.string]
                    )
                }
                continue
            }
            finished.append(month)
        }
        if !finished.isEmpty {
            await repository.log(
                .warn,
                "Finished removing the previews of \(finished.map(\.string).joined(separator: ", ")); the app had stopped half way"
            )
        }
        return finished
    }

    /// A removal that failed half way (a disk error, or the job being stopped) is no longer
    /// under way, so it must not be finished blind at the next launch. It stays asked for: the
    /// next confirmed push finishes it, after checking the month's decisions again. Written from
    /// a task of its own, because a stopped job's task refuses every database write.
    private func giveUp(_ month: MonthKey, since started: Date, runId: Int64, error: any Error) async throws {
        let (database, repository) = (database, repository)
        let detail = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
        try await Task {
            try await database.writer.write { db in
                try db.execute(
                    sql: """
                        UPDATE scope SET discardingSince = NULL,
                            discardRequestedAt = COALESCE(discardRequestedAt, ?)
                        WHERE month = ?
                        """,
                    arguments: [started, month.string]
                )
            }
            try await repository.finishRun(runId, outcome: .failed, detail: detail)
        }.value
    }

    private func settle(_ month: MonthKey) async throws {
        try await database.writer.write { db in try settle(month, in: db) }
    }

    /// The removal is over: nothing waits for a push, nothing is under way.
    private func settle(_ month: MonthKey, in db: Database) throws {
        try db.execute(
            sql: "UPDATE scope SET discardRequestedAt = NULL, discardingSince = NULL WHERE month = ?",
            arguments: [month.string]
        )
    }

    func pendingCount(in month: MonthKey) async throws -> Int {
        try await database.writer.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM verdict v JOIN asset a ON a.id = v.assetId
                    WHERE a.scopeMonth = ? AND v.push = 'pending'
                    """,
                arguments: [month.string]
            ) ?? 0
        }
    }

    /// Per-month bytes actually on disk, plus the total — what the storage screen shows.
    func storageReport() async throws -> [(month: MonthKey, bytes: Int)] {
        let months = try await repository.scopeSummaries().map(\.key)
        let onDisk = Set(fileStore.months())
        return (months + onDisk.subtracting(months))
            .sorted(by: >)
            .map { (month: $0, bytes: fileStore.bytes(inMonth: $0)) }
            .filter { $0.bytes > 0 }
    }
}
