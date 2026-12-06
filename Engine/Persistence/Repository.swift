import Foundation
import GRDB

/// Reads and writes the engines and the screens share. Everything observable by the UI is a
/// database row, so a screen never has to ask an engine what it is doing.
struct Repository: Sendable {
    let database: AppDatabase
    let dateSource: DateSource

    private var writer: any DatabaseWriter { database.writer }

    // MARK: - Log

    static let logEntryLimit = 500
    static let logRetention: TimeInterval = 30 * 24 * 60 * 60

    func log(
        _ level: LogLevel,
        _ message: String,
        assetId: String? = nil,
        runId: Int64? = nil,
        summary: Bool = false
    ) async {
        try? await writer.write { db in
            var entry = LogEntry(
                at: dateSource.now(),
                level: level,
                message: message,
                assetId: assetId,
                runId: runId,
                summary: summary
            )
            try entry.insert(db)
        }
    }

    /// Keep the log small: last 500 entries or 30 days, whichever bites first.
    func pruneLog() async {
        let cutoff = dateSource.now().addingTimeInterval(-Self.logRetention)
        try? await writer.write { db in
            try db.execute(sql: "DELETE FROM logEntry WHERE at < ?", arguments: [cutoff])
            try db.execute(
                sql: """
                DELETE FROM logEntry WHERE id NOT IN (
                    SELECT id FROM logEntry ORDER BY id DESC LIMIT ?
                )
                """,
                arguments: [Self.logEntryLimit]
            )
        }
    }

    func recentLog(limit: Int = Repository.logEntryLimit) async throws -> [LogEntry] {
        try await writer.read { db in
            try LogEntry.order(Column("id").desc).limit(limit).fetchAll(db)
        }
    }

    // MARK: - Runs

    func startRun(kind: SyncRunKind) async throws -> Int64 {
        try await writer.write { db in
            var run = SyncRun(kind: kind, startedAt: dateSource.now())
            try run.insert(db)
            return run.id!
        }
    }

    func finishRun(
        _ id: Int64,
        outcome: SyncOutcome,
        queued: Int = 0,
        done: Int = 0,
        failed: Int = 0,
        bytes: Int = 0,
        detail: String? = nil
    ) async throws {
        try await writer.write { db in
            guard var run = try SyncRun.fetchOne(db, key: id) else { return }
            run.finishedAt = dateSource.now()
            run.outcome = outcome
            run.queued = queued
            run.done = done
            run.failed = failed
            run.bytes = bytes
            run.detail = detail
            try run.update(db)
        }
    }

    /// When a run of this kind last finished well; any kind when nil. `delivered` asks for one
    /// that moved something, so "last on Immich" is the last push that carried a change and
    /// not the last one that found nothing to do.
    func lastSucceededRun(kind: SyncRunKind? = nil, delivered: Bool = false) async throws -> Date? {
        try await writer.read { db in
            var request = SyncRun.filter(Column("outcome") == SyncOutcome.succeeded.rawValue)
            if let kind { request = request.filter(Column("kind") == kind.rawValue) }
            if delivered { request = request.filter(Column("done") > 0) }
            return try request
                .select(max(Column("finishedAt")), as: Date.self)
                .fetchOne(db)
        }
    }

    func runs(limit: Int = 50) async throws -> [SyncRun] {
        try await writer.read { db in
            try SyncRun.order(Column("id").desc).limit(limit).fetchAll(db)
        }
    }

    // MARK: - Scopes

    func scopes() async throws -> [Scope] {
        try await writer.read { db in
            try Scope.order(Column("month").desc).fetchAll(db)
        }
    }

    func scope(_ month: MonthKey) async throws -> Scope? {
        try await writer.read { db in try Scope.fetchOne(db, key: month.string) }
    }

    // MARK: - Assets

    func assets(in month: MonthKey) async throws -> [Asset] {
        try await writer.read { db in
            try Asset
                .filter(Column("scopeMonth") == month.string)
                .order(Column("fileCreatedAt"), Column("id"))
                .fetchAll(db)
        }
    }

    func asset(id: String) async throws -> Asset? {
        try await writer.read { db in try Asset.fetchOne(db, key: id) }
    }

    func localCopy(assetId: String) async throws -> LocalCopy? {
        try await writer.read { db in try LocalCopy.fetchOne(db, key: assetId) }
    }

    func verdict(assetId: String) async throws -> Verdict? {
        try await writer.read { db in try Verdict.fetchOne(db, key: assetId) }
    }
}
