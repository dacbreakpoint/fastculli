import Foundation
import GRDB

/// Brings Previews and thumbnails down.
///
/// Resumability is structural: the queue *is* the set of LocalCopies in `queued`, so "resume"
/// means "run the queue again". Nothing is held in memory that a crash could lose.
struct DownloadEngine: Sendable {
    let client: ImmichClient
    let database: AppDatabase
    let repository: Repository
    let fileStore: FileStore
    let space: any SpaceProvider
    let dateSource: DateSource
    /// Several connections at once: thousands of small files, one server.
    var concurrency: Int = 5
    /// A file that failed this many times is parked as `failed` rather than retried forever.
    /// Only answers count: a request that never reached the server says nothing about the file.
    var retryLimit: Int = 3
    /// This many requests in a row that never reached the server, and the run stops to wait for
    /// the network instead of burning through the queue. Never fewer than the files in flight,
    /// so one tunnel that takes all of them down at once is enough.
    var networkLossLimit: Int = 3
    /// Injected so tests do not sleep.
    var backoff: @Sendable (Int) async -> Void = { attempt in
        try? await Task.sleep(for: .milliseconds(200 * (1 << min(attempt, 5))))
    }

    enum Outcome: String, Sendable, Equatable {
        case finished
        case pausedForStorage
        case refusedForStorage
        case cancelled
        /// The server stopped answering: a tunnel, a dead Wi-Fi, a server behind a VPN. Nothing
        /// was counted against any file; the rest stays queued and continues when it is back.
        case waitingForNetwork
        case failed
    }

    struct Report: Sendable, Equatable {
        var outcome: Outcome
        var queued: Int
        var done: Int
        var failed: Int
        var bytes: Int
        var reason: String?
        var runId: Int64?
    }

    /// Counted over the months of the run, previews already here included: a month that stopped
    /// at 88 of 288 resumes at 88 of 288, not at 0 of 200.
    struct Progress: Sendable, Equatable {
        var done: Int
        var total: Int
        var failed: Int
        var bytes: Int
        var current: String?
    }

    // MARK: - Queueing

    /// In-flight downloads return to the queue. Called on launch and before every run.
    func recoverInFlight() async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE localCopy SET state = 'queued', updatedAt = ? WHERE state = 'downloading'",
                arguments: [dateSource.now()]
            )
        }
    }

    /// LocalCopies that say `local` but whose files are not on disk go back into the queue, so
    /// the screens stop promising photos that are not there and the next download fetches
    /// them. Asks no server; one line in the log when it finds any. Returns how many.
    @discardableResult
    func reconcileLocal() async throws -> Int {
        let local = try await database.writer.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT c.assetId AS id, a.scopeMonth AS month FROM localCopy c
                    JOIN asset a ON a.id = c.assetId WHERE c.state = 'local'
                    """
            ).map { (id: $0["id"] as String, month: $0["month"] as String) }
        }
        let missing = local.filter { item in
            guard let month = MonthKey(item.month) else { return false }
            return !fileStore.isUsable(assetId: item.id, month: month, size: .preview)
                || !fileStore.isUsable(assetId: item.id, month: month, size: .thumbnail)
        }
        guard !missing.isEmpty else { return 0 }
        let now = dateSource.now()
        try await database.writer.write { db in
            for item in missing {
                try db.execute(
                    sql: """
                        UPDATE localCopy SET state = 'queued', failed = 0, attempts = 0,
                            previewBytes = NULL, thumbnailBytes = NULL, updatedAt = ?
                        WHERE assetId = ?
                        """,
                    arguments: [now, item.id]
                )
            }
        }
        await repository.log(
            .warn,
            "\(missing.count) preview\(missing.count == 1 ? " was" : "s were") no longer on this device; queued to come down again when the server answers"
        )
        return missing.count
    }

    /// Put every Asset of these months that has no usable file into the queue. Returns the queue size.
    ///
    /// A copy that was discarded stays discarded unless `includingDiscarded` says otherwise: the
    /// user let that month go, and an automatic sync or a re-check must not quietly bring it all
    /// back. Only "Download" and "Download again" ask for that. New Assets have no copy at all,
    /// so the current month's new photos still come down on their own.
    @discardableResult
    func enqueue(months: [MonthKey], includingDiscarded: Bool = false) async throws -> Int {
        let now = dateSource.now()
        var queued = 0
        for month in months {
            let assets = try await repository.assets(in: month).filter { $0.missingSince == nil }
            let copies = try await database.writer.write { db -> Int in
                var count = 0
                for asset in assets {
                    let existing = try LocalCopy.fetchOne(db, key: asset.id)
                    let filesPresent = fileStore.isUsable(assetId: asset.id, month: month, size: .preview)
                        && fileStore.isUsable(assetId: asset.id, month: month, size: .thumbnail)

                    if let existing, existing.state == .local, filesPresent { continue }
                    if !includingDiscarded, existing?.state == .discarded { continue }

                    var copy = existing ?? LocalCopy(
                        assetId: asset.id,
                        state: .queued,
                        attempts: 0,
                        failed: false,
                        previewBytes: nil,
                        thumbnailBytes: nil,
                        lastError: nil,
                        updatedAt: now
                    )
                    copy.state = .queued
                    copy.failed = false
                    copy.attempts = 0
                    copy.updatedAt = now
                    try copy.save(db)
                    count += 1
                }
                return count
            }
            queued += copies
        }
        if includingDiscarded {
            // Asking for the previews back takes back a removal that was waiting for a push,
            // and one that stopped half way, so the next launch does not finish it.
            try await database.writer.write { db in
                try db.execute(
                    sql: """
                        UPDATE scope SET discardRequestedAt = NULL, discardingSince = NULL
                        WHERE month IN \(months.sqlPlaceholders)
                        """,
                    arguments: months.sqlArguments
                )
            }
        }
        return queued
    }

    /// "Retry failed (N)": clear the park flag and the attempt counter.
    @discardableResult
    func requeueFailed() async throws -> Int {
        try await database.writer.write { db in
            let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM localCopy WHERE failed = 1") ?? 0
            try db.execute(
                sql: "UPDATE localCopy SET failed = 0, attempts = 0, state = 'queued', updatedAt = ? WHERE failed = 1",
                arguments: [dateSource.now()]
            )
            return count
        }
    }

    func readyCount(months: [MonthKey]) async throws -> Int {
        try await database.writer.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM localCopy c JOIN asset a ON a.id = c.assetId
                    WHERE c.state = 'queued' AND c.failed = 0 AND a.scopeMonth IN \(months.sqlPlaceholders)
                    """,
                arguments: months.sqlArguments
            ) ?? 0
        }
    }

    // MARK: - Running

    /// Work the queue until it is empty, the storage reserve is reached, or the task is cancelled.
    func run(
        months: [MonthKey],
        progress: @escaping @Sendable (Progress) -> Void = { _ in }
    ) async -> Report {
        let runId = try? await repository.startRun(kind: .download)
        try? await recoverInFlight()

        let queued = (try? await readyCount(months: months)) ?? 0
        guard queued > 0 else {
            let report = Report(outcome: .finished, queued: 0, done: 0, failed: 0, bytes: 0, reason: nil, runId: runId)
            await finish(report, runId: runId, months: months)
            return report
        }

        // Refuse to start a run that cannot fit.
        let samples = (try? await repository.sizeSamples()) ?? SizeSamples(
            id: 1, previewCount: 0, previewBytes: 0, thumbnailCount: 0, thumbnailBytes: 0
        )
        let needed = Estimator.estimate(assetCount: queued, samples: samples).bytes
        let assessment = StorageAssessment(estimateBytes: needed, space: space)
        if !assessment.fits {
            let reason = "Not enough room: \(ByteText.short(needed)) needed, \(ByteText.short(assessment.usableBytes)) free above the \(ByteText.short(assessment.reserveBytes)) reserve."
            let report = Report(
                outcome: .refusedForStorage, queued: queued, done: 0, failed: 0, bytes: 0, reason: reason, runId: runId
            )
            await finish(report, runId: runId, months: months)
            return report
        }

        let already = (try? await localTotals(months: months)) ?? (count: 0, bytes: 0)
        progress(Progress(done: already.count, total: already.count + queued, failed: 0, bytes: already.bytes))

        var done = 0
        var failedNow = 0
        var bytes = 0
        var outcome: Outcome = .finished
        var reason: String?

        // Each pass is one attempt at everything still queued; a file gets `retryLimit` of them.
        for attempt in 0..<retryLimit {
            if attempt > 0 { await backoff(attempt) }
            let ids = (try? await readyIds(months: months)) ?? []
            if ids.isEmpty { break }

            let doneSoFar = done
            let bytesSoFar = bytes
            let result = await runPass(ids: ids, runId: runId) { partial in
                progress(Progress(
                    done: already.count + doneSoFar + partial.done,
                    total: already.count + queued,
                    failed: 0,
                    bytes: already.bytes + bytesSoFar + partial.bytes,
                    current: partial.current
                ))
            }
            done += result.done
            bytes += result.bytes

            if let stopped = result.stopped {
                outcome = stopped
                reason = result.reason
                break
            }
        }

        // Any child tasks cancelled when the run stopped (Pause, storage limit, network loss) may
        // have had their DB rollback rejected by GRDB due to task cancellation. Re-queue them from
        // a fresh uncancelled Task before `finish` inspects the queue.
        if outcome != .finished {
            await Task { try? await self.recoverInFlight() }.value
        }

        // Passes ran out with files still queued that only ever met a dead connection.
        if outcome == .finished, let left = try? await readyCount(months: months), left > 0 {
            outcome = .waitingForNetwork
            reason = Self.waitingReason(left)
        }

        failedNow = await Task { (try? await self.failedCount(months: months)) ?? 0 }.value
        if outcome == .finished, failedNow > 0 {
            reason = "\(failedNow) file(s) failed \(retryLimit) times and are parked. Use Retry failed."
        }

        let report = Report(
            outcome: outcome, queued: queued, done: done, failed: failedNow, bytes: bytes, reason: reason, runId: runId
        )
        await finish(report, runId: runId, months: months)
        return report
    }

    // MARK: - One pass

    private struct PassResult: Sendable {
        var done = 0
        var bytes = 0
        var current: String?
        var stopped: Outcome?
        var reason: String?
    }

    private func runPass(
        ids: [String],
        runId: Int64?,
        progress: @escaping @Sendable (PassResult) -> Void
    ) async -> PassResult {
        var result = PassResult()
        var iterator = ids.makeIterator()

        let lossLimit = max(networkLossLimit, concurrency)
        var lostInARow = 0

        await withTaskGroup(of: ItemOutcome.self) { group in
            var started = 0
            while started < concurrency, let id = iterator.next() {
                group.addTask { await self.downloadOne(assetId: id, runId: runId) }
                started += 1
            }

            while let item = await group.next() {
                if item.bytes > 0 {
                    result.done += 1
                    result.bytes += item.bytes
                }
                lostInARow = item.unreached ? lostInARow + 1 : 0
                result.current = item.assetId
                progress(result)

                if item.outOfSpace {
                    result.stopped = .pausedForStorage
                    result.reason = "Paused: this device ran out of storage. Free up space to continue."
                    group.cancelAll()
                    break
                }
                if Task.isCancelled {
                    result.stopped = .cancelled
                    result.reason = "Paused."
                    group.cancelAll()
                    break
                }
                if lostInARow >= lossLimit {
                    result.stopped = .waitingForNetwork
                    result.reason = Self.waitingReason(nil)
                    group.cancelAll()
                    break
                }
                if space.freeBytes < space.reserveBytes {
                    result.stopped = .pausedForStorage
                    result.reason = "Paused: only \(ByteText.short(space.freeBytes)) left, which is inside the \(ByteText.short(space.reserveBytes)) reserve."
                    group.cancelAll()
                    break
                }
                if let next = iterator.next() {
                    group.addTask { await self.downloadOne(assetId: next, runId: runId) }
                }
            }
        }
        return result
    }

    private struct ItemOutcome: Sendable {
        var assetId: String
        var bytes: Int
        var error: String?
        /// The request never reached the server, or was cut off: not the file's fault.
        var unreached = false
        /// Writing the preview or updating SQLite ran out of disk space.
        var outOfSpace = false
    }

    /// True when an error (or any of its underlying errors) indicates the device ran out of disk
    /// space (`NSFileWriteOutOfSpaceError`, `ENOSPC`, `EDQUOT`, or `SQLITE_FULL`).
    static func isOutOfSpace(_ error: any Error) -> Bool {
        if let cocoa = error as? CocoaError, cocoa.code == .fileWriteOutOfSpace {
            return true
        }
        if let posix = error as? POSIXError, posix.code == .ENOSPC || posix.code == .EDQUOT {
            return true
        }
        if let dbError = error as? DatabaseError, dbError.resultCode == .SQLITE_FULL {
            return true
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain
            && (nsError.code == Int(ENOSPC) || nsError.code == Int(EDQUOT)) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? any Error,
           isOutOfSpace(underlying) {
            return true
        }
        if let multiple = nsError.userInfo[NSMultipleUnderlyingErrorsKey] as? [any Error],
           multiple.contains(where: isOutOfSpace) {
            return true
        }
        return false
    }

    private func downloadOne(assetId: String, runId: Int64?) async -> ItemOutcome {
        guard let asset = try? await repository.asset(id: assetId),
              let month = MonthKey(asset.scopeMonth)
        else {
            return ItemOutcome(assetId: assetId, bytes: 0, error: "unknown asset")
        }

        try? await database.writer.write { db in
            if var copy = try LocalCopy.fetchOne(db, key: assetId) {
                copy.state = .downloading
                copy.updatedAt = dateSource.now()
                try copy.update(db)
            }
        }

        var wroteFiles = false
        do {
            // Both sizes: the grid stays fast on 250 px, the viewer stays sharp on 1440 px.
            let preview = try await client.thumbnail(assetId: assetId, size: .preview)
            let thumbnail = try await client.thumbnail(assetId: assetId, size: .thumbnail)
            wroteFiles = true
            try fileStore.write(preview, assetId: assetId, month: month, size: .preview)
            try fileStore.write(thumbnail, assetId: assetId, month: month, size: .thumbnail)

            try await database.writer.write { db in
                if var copy = try LocalCopy.fetchOne(db, key: assetId) {
                    copy.state = .local
                    copy.failed = false
                    copy.previewBytes = preview.count
                    copy.thumbnailBytes = thumbnail.count
                    copy.lastError = nil
                    copy.updatedAt = dateSource.now()
                    try copy.update(db)
                }
                // The snapshot a conflict is later measured against: the server's flag at the
                // moment we took the picture off it.
                if var stored = try Asset.fetchOne(db, key: assetId), stored.favoriteAtSync == nil {
                    stored.favoriteAtSync = stored.serverFavorite
                    try stored.update(db)
                }
                if var samples = try SizeSamples.fetchOne(db, key: SizeSamples.singletonId) {
                    samples.previewCount += 1
                    samples.previewBytes += preview.count
                    samples.thumbnailCount += 1
                    samples.thumbnailBytes += thumbnail.count
                    try samples.update(db)
                }
            }
            return ItemOutcome(assetId: assetId, bytes: preview.count + thumbnail.count, error: nil)
        } catch let error as ImmichError where error.isGone {
            // The photo left the server between the walk and the download. Retrying it three
            // times would only park it forever and keep the month from ever being done, so it
            // joins the assets the app knows are gone and its queue entry goes.
            try? await database.writer.write { db in
                if var stored = try Asset.fetchOne(db, key: assetId), stored.missingSince == nil {
                    stored.missingSince = dateSource.now()
                    try stored.update(db)
                }
                _ = try LocalCopy.deleteOne(db, key: assetId)
            }
            await repository.log(
                .warn,
                "\(assetId) is no longer on the server, so there is nothing to download",
                assetId: assetId,
                runId: runId
            )
            return ItemOutcome(assetId: assetId, bytes: 0, error: "no longer on the server")
        } catch let error as ImmichError where error.isTransport {
            if wroteFiles { fileStore.remove(assetId: assetId, month: month) }
            // A tunnel, a dead Wi-Fi or the run being stopped. The file goes back in the queue
            // as it was: three seconds underground must not park a whole month as failed.
            // Written from an uncancelled Task so GRDB does not reject the rollback on Pause.
            let text = error.errorDescription ?? "\(error)"
            await requeueUnchanged(assetId: assetId, error: text)
            return ItemOutcome(assetId: assetId, bytes: 0, error: text, unreached: true)
        } catch is CancellationError {
            if wroteFiles { fileStore.remove(assetId: assetId, month: month) }
            await requeueUnchanged(assetId: assetId, error: nil)
            return ItemOutcome(assetId: assetId, bytes: 0, error: nil, unreached: true)
        } catch where Self.isOutOfSpace(error) {
            // The disk filled up before the reserve guard could stop us. Clean up any half-written
            // pair, leave the file queued (never parked as failed), and signal the pass to pause.
            if wroteFiles { fileStore.remove(assetId: assetId, month: month) }
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            await requeueUnchanged(assetId: assetId, error: text)
            return ItemOutcome(assetId: assetId, bytes: 0, error: text, outOfSpace: true)
        } catch {
            if wroteFiles { fileStore.remove(assetId: assetId, month: month) }
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            let parked = try? await database.writer.write { db -> Bool in
                guard var copy = try LocalCopy.fetchOne(db, key: assetId) else { return false }
                copy.attempts += 1
                copy.state = .queued
                copy.lastError = text
                copy.failed = copy.attempts >= retryLimit
                copy.updatedAt = dateSource.now()
                try copy.update(db)
                return copy.failed
            }
            if parked == true {
                await repository.log(
                    .bad, "\(assetId) failed \(retryLimit) times, parked: \(text)", assetId: assetId, runId: runId
                )
            }
            return ItemOutcome(assetId: assetId, bytes: 0, error: text)
        }
    }

    /// Return a copy to `queued` without incrementing attempts or parking it, from a fresh Task
    /// so cancellation of the enclosing download task does not make GRDB refuse the write.
    private func requeueUnchanged(assetId: String, error: String?) async {
        let (database, now) = (database, dateSource.now())
        await Task {
            try? await database.writer.write { db in
                guard var copy = try LocalCopy.fetchOne(db, key: assetId) else { return }
                copy.state = .queued
                if let error { copy.lastError = error }
                copy.updatedAt = now
                try copy.update(db)
            }
        }.value
    }

    // MARK: - Bookkeeping

    static func waitingReason(_ left: Int?) -> String {
        let what = left.map { "\($0) preview\($0 == 1 ? "" : "s") stay" } ?? "The rest stays"
        return "Waiting for the network. \(what) queued and continue on their own."
    }

    /// What is already on this phone in these months, for progress that starts where it stopped.
    private func localTotals(months: [MonthKey]) async throws -> (count: Int, bytes: Int) {
        try await database.writer.read { db in
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) AS n,
                        COALESCE(SUM(COALESCE(c.previewBytes, 0) + COALESCE(c.thumbnailBytes, 0)), 0) AS b
                    FROM localCopy c JOIN asset a ON a.id = c.assetId
                    WHERE c.state = 'local' AND a.scopeMonth IN \(months.sqlPlaceholders)
                    """,
                arguments: months.sqlArguments
            )
            return (count: row?["n"] ?? 0, bytes: row?["b"] ?? 0)
        }
    }

    private func readyIds(months: [MonthKey]) async throws -> [String] {
        try await database.writer.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT c.assetId FROM localCopy c JOIN asset a ON a.id = c.assetId
                    WHERE c.state = 'queued' AND c.failed = 0 AND a.scopeMonth IN \(months.sqlPlaceholders)
                    ORDER BY a.scopeMonth DESC, a.fileCreatedAt ASC
                    """,
                arguments: months.sqlArguments
            )
        }
    }

    private func failedCount(months: [MonthKey]) async throws -> Int {
        try await database.writer.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM localCopy c JOIN asset a ON a.id = c.assetId
                    WHERE c.failed = 1 AND a.scopeMonth IN \(months.sqlPlaceholders)
                    """,
                arguments: months.sqlArguments
            ) ?? 0
        }
    }

    /// One summary line per run, plus the run row. Never a line per file. A month whose queue ran
    /// dry with nothing left queued, downloading, or parked is synced as of now; what it holds is
    /// read off its copies, not written down here. Runs in an uncancelled Task so a paused run
    /// still persists its run outcome and log line.
    private func finish(_ report: Report, runId: Int64?, months: [MonthKey]) async {
        let now = dateSource.now()
        await Task {
            try? await self.database.writer.write { db in
                try db.execute(
                    sql: """
                        UPDATE scope SET lastSyncAt = ?
                        WHERE month IN \(months.sqlPlaceholders)
                        AND NOT EXISTS (
                            SELECT 1 FROM localCopy c JOIN asset a ON a.id = c.assetId
                            WHERE c.state IN ('queued', 'downloading')
                            AND a.missingSince IS NULL
                            AND a.scopeMonth = scope.month
                        )
                        """,
                    arguments: StatementArguments([now]) + months.sqlArguments
                )
            }

            guard let runId else { return }
            let outcome: SyncOutcome
            let level: LogLevel
            switch report.outcome {
            case .finished:
                outcome = report.failed > 0 ? .failed : .succeeded
                level = report.failed > 0 ? .warn : .ok
            case .pausedForStorage, .refusedForStorage:
                outcome = .paused
                level = .bad
            case .cancelled:
                outcome = .cancelled
                level = .warn
            case .waitingForNetwork:
                outcome = .paused
                level = .warn
            case .failed:
                outcome = .failed
                level = .bad
            }

            try? await self.repository.finishRun(
                runId,
                outcome: outcome,
                queued: report.queued,
                done: report.done,
                failed: report.failed,
                bytes: report.bytes,
                detail: report.reason
            )

            var message = "Download run: \(report.done) of \(report.queued) preview(s), \(ByteText.short(report.bytes))"
            if report.failed > 0 { message += ", \(report.failed) failed" }
            if let reason = report.reason { message += " — \(reason)" }
            await self.repository.log(level, message, runId: runId, summary: true)
        }.value
    }
}

extension Array where Element == MonthKey {
    /// `(?, ?, ?)`, one placeholder per month, for `scopeMonth IN \(months.sqlPlaceholders)`.
    /// The months themselves travel as `sqlArguments`, bound rather than spliced into the text.
    var sqlPlaceholders: String {
        "(" + map { _ in "?" }.joined(separator: ", ") + ")"
    }

    var sqlArguments: StatementArguments {
        StatementArguments(map(\.string))
    }
}
