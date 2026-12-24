import XCTest
import GRDB
@testable import FastCulli

/// Holds the task so the progress callback can cancel the run it is reporting on.
private final class CancelBox: @unchecked Sendable {
    var task: Task<DownloadEngine.Report, Never>?
}

/// Collects the progress a run reports, from whichever thread it reports on.
private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [DownloadEngine.Progress] = []
    var values: [DownloadEngine.Progress] { lock.withLock { _values } }
    func record(_ progress: DownloadEngine.Progress) { lock.withLock { _values.append(progress) } }
}

/// Counts writes so a test can throw an out-of-space error on a specific write (e.g. a
/// thumbnail after its preview already landed) without racing across tasks.
private final class WriteLimitBox: @unchecked Sendable {
    private let lock = NSLock()
    private var writes = 0
    let failAfter: Int
    let error: any Error

    init(failAfter: Int, error: any Error = CocoaError(.fileWriteOutOfSpace)) {
        self.failAfter = failAfter
        self.error = error
    }

    func write(_ data: Data, to url: URL) throws {
        let shouldFail: Bool = lock.withLock {
            writes += 1
            return writes > failAfter
        }
        if shouldFail { throw error }
        try data.write(to: url, options: .atomic)
    }
}

final class DownloadTests: EngineTestCase {

    private func enumerator(pageSize: Int = 1000) -> Enumerator {
        Enumerator(
            client: client(),
            database: database,
            repository: repository,
            dateSource: dateSource,
            pageSize: pageSize
        )
    }

    private func engine(
        concurrency: Int = 5,
        retryLimit: Int = 3,
        previewsOverCellular: Bool = true,
        space: (any SpaceProvider)? = nil,
        fileStore: FileStore? = nil
    ) -> DownloadEngine {
        DownloadEngine(
            client: client(previewsOverCellular: previewsOverCellular),
            database: database,
            repository: repository,
            fileStore: fileStore ?? self.fileStore,
            space: space ?? self.space,
            dateSource: dateSource,
            concurrency: concurrency,
            retryLimit: retryLimit,
            backoff: { _ in }
        )
    }

    /// Enumerate one month so there are Assets to download.
    @discardableResult
    private func prepare(count: Int, month: MonthKey? = nil) async throws -> MonthKey {
        let month = month ?? thisMonth
        seedAssets(month: month, count: count)
        try await pick([thisMonth])
        if month != thisMonth { try await pick([month]) }
        _ = try await enumerator().enumerate(month)
        return month
    }

    // MARK: - Happy path

    func testDownloadsBothSizesIntoAPerMonthFolderAndRecordsTheBytes() async throws {
        try await prepare(count: 8)
        let engine = engine()

        let queued = try await engine.enqueue(months: [thisMonth])
        XCTAssertEqual(queued, 8)

        let report = await engine.run(months: [thisMonth])

        XCTAssertEqual(report.outcome, .finished)
        XCTAssertEqual(report.done, 8)
        XCTAssertEqual(report.failed, 0)
        XCTAssertEqual(report.bytes, 8 * (40_000 + 6_000))

        for index in 0..<8 {
            let id = "2026-09-0\(index)"
            XCTAssertTrue(fileStore.exists(assetId: id, month: thisMonth, size: .preview), "\(id) preview")
            XCTAssertTrue(fileStore.exists(assetId: id, month: thisMonth, size: .thumbnail), "\(id) thumbnail")
        }
        XCTAssertEqual(fileStore.bytes(inMonth: thisMonth), 8 * 46_000)

        let copy = try await repository.localCopy(assetId: "2026-09-00")
        XCTAssertEqual(copy?.state, .local)
        XCTAssertEqual(copy?.previewBytes, 40_000)
        XCTAssertEqual(copy?.thumbnailBytes, 6_000)

        let scope = try await repository.scope(thisMonth)
        XCTAssertNotNil(scope?.lastSyncAt)
        let summary = try await repository.scopeSummaries().first { $0.key == thisMonth }
        XCTAssertEqual(summary?.isFullyLocal, true)
        XCTAssertEqual(summary?.isDownloading, false)
    }

    func testTheSnapshotOfTheServerFlagIsTakenAtDownloadTime() async throws {
        seedAssets(month: thisMonth, count: 3, favouriteEvery: 3)
        try await pick([thisMonth])
        _ = try await enumerator().enumerate(thisMonth)

        var asset = try await repository.asset(id: "2026-09-00")
        XCTAssertEqual(asset?.serverFavorite, true)
        XCTAssertNil(asset?.favoriteAtSync, "not until the picture is actually on the device")

        let engine = engine()
        _ = try await engine.enqueue(months: [thisMonth])
        _ = await engine.run(months: [thisMonth])

        asset = try await repository.asset(id: "2026-09-00")
        XCTAssertEqual(asset?.favoriteAtSync, true)
        asset = try await repository.asset(id: "2026-09-01")
        XCTAssertEqual(asset?.favoriteAtSync, false)
    }

    func testMeasuredBytesReplaceTheEstimateConstant() async throws {
        try await prepare(count: 25)
        let engine = engine()
        _ = try await engine.enqueue(months: [thisMonth])
        _ = await engine.run(months: [thisMonth])

        let samples = try await repository.sizeSamples()
        XCTAssertEqual(samples.previewCount, 25)
        XCTAssertEqual(samples.measuredPreviewBytes, 40_000)
        XCTAssertEqual(samples.measuredThumbnailBytes, 6_000)

        let estimate = Estimator.estimate(assetCount: 100, samples: samples)
        XCTAssertTrue(estimate.measured)
        XCTAssertEqual(estimate.bytes, 100 * 46_000)
    }

    func testFilesLiveUnderAPerMonthFolderExcludedFromBackup() async throws {
        try await prepare(count: 2)
        let engine = engine()
        _ = try await engine.enqueue(months: [thisMonth])
        _ = await engine.run(months: [thisMonth])

        let directory = fileStore.monthDirectory(thisMonth)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertEqual(directory.lastPathComponent, "2026-09")
        let values = try fileStore.root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    // MARK: - Resume

    func testKillingTheAppMidRunResumesWithoutDownloadingAnythingTwice() async throws {
        try await prepare(count: 10)
        let engine = engine(concurrency: 1)
        _ = try await engine.enqueue(months: [thisMonth])

        // iOS kills the app after a few files: the run task is cancelled where it stands.
        let box = CancelBox()
        box.task = Task {
            await engine.run(months: [thisMonth]) { progress in
                if progress.done >= 4 { box.task?.cancel() }
            }
        }
        let interrupted = await box.task!.value
        XCTAssertEqual(interrupted.outcome, .cancelled)

        let landed = try await database.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM localCopy WHERE state = 'local'") ?? 0
        }
        XCTAssertGreaterThan(landed, 0)
        XCTAssertLessThan(landed, 10)

        // Whatever was in flight when the process died is left as `downloading` in the database.
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE localCopy SET state = 'downloading' WHERE assetId IN (SELECT assetId FROM localCopy WHERE state = 'queued' LIMIT 2)"
            )
        }
        server.resetRecording()

        // Reopening the app: resuming is just running the queue again.
        let report = await engine.run(months: [thisMonth])

        XCTAssertEqual(report.outcome, .finished)
        XCTAssertEqual(report.queued, 10 - landed, "only what was left is queued")
        let copies = try await database.writer.read { db in try LocalCopy.fetchAll(db) }
        XCTAssertEqual(copies.count, 10)
        XCTAssertTrue(copies.allSatisfy { $0.state == .local })
        XCTAssertEqual(
            server.requests(matching: "/thumbnail").count,
            (10 - landed) * 2,
            "nothing already on disk was fetched twice"
        )
    }

    func testAlreadyDownloadedFilesAreNotQueuedAgain() async throws {
        try await prepare(count: 6)
        let engine = engine()
        _ = try await engine.enqueue(months: [thisMonth])
        _ = await engine.run(months: [thisMonth])
        server.resetRecording()

        let requeued = try await engine.enqueue(months: [thisMonth])
        XCTAssertEqual(requeued, 0)

        let report = await engine.run(months: [thisMonth])
        XCTAssertEqual(report.queued, 0)
        XCTAssertEqual(server.requests(matching: "/thumbnail").count, 0)
    }

    func testAFileWhoseBytesVanishedFromDiskIsQueuedAgain() async throws {
        try await prepare(count: 3)
        let engine = engine()
        _ = try await engine.enqueue(months: [thisMonth])
        _ = await engine.run(months: [thisMonth])

        try FileManager.default.removeItem(
            at: fileStore.url(assetId: "2026-09-01", month: thisMonth, size: .preview)
        )
        let requeued = try await engine.enqueue(months: [thisMonth])
        XCTAssertEqual(requeued, 1)
    }

    func testPreviewsRemovedBehindTheAppsBackAreQueuedAgainWithoutAskingTheServer() async throws {
        try await prepare(count: 4)
        let engine = engine()
        _ = try await engine.enqueue(months: [thisMonth])
        _ = await engine.run(months: [thisMonth])
        try FileManager.default.removeItem(at: fileStore.monthDirectory(thisMonth))
        server.inject(.transportError, forPathContaining: "/api/")
        server.resetRecording()

        let found = try await engine.reconcileLocal()

        XCTAssertEqual(found, 4)
        XCTAssertTrue(server.requests.isEmpty, "the train has no network: nothing was asked")
        let summary = try await repository.scopeSummaries().first
        XCTAssertEqual(summary?.localCount, 0, "the screens stop promising photos that are not there")
        XCTAssertEqual(summary?.queuedCount, 4, "and the next download brings them back")
        let again = try await engine.reconcileLocal()
        XCTAssertEqual(again, 0)
    }

    // MARK: - Retry and failure

    func testAFileThatFailsThreeTimesIsParkedAndTheRestStillLand() async throws {
        try await prepare(count: 5)
        server.inject(.status(500), forPathContaining: "2026-09-02/thumbnail")

        let engine = engine(concurrency: 2)
        _ = try await engine.enqueue(months: [thisMonth])
        let report = await engine.run(months: [thisMonth])

        XCTAssertEqual(report.done, 4)
        XCTAssertEqual(report.failed, 1)
        XCTAssertEqual(report.outcome, .finished)

        let broken = try await repository.localCopy(assetId: "2026-09-02")
        XCTAssertEqual(broken?.attempts, 3, "three attempts, then parked — not retried forever")
        XCTAssertEqual(broken?.failed, true)
        XCTAssertEqual(broken?.state, .queued, "failed is a substate of queued, not a state of its own")
        XCTAssertNotNil(broken?.lastError)

        let healthy = try await repository.localCopy(assetId: "2026-09-00")
        XCTAssertEqual(healthy?.state, .local)
    }

    func testRetryFailedRequeuesOnlyTheParkedOnes() async throws {
        try await prepare(count: 4)
        server.inject(.status(500), forPathContaining: "2026-09-01/thumbnail", times: 3)

        let engine = engine(concurrency: 1)
        _ = try await engine.enqueue(months: [thisMonth])
        _ = await engine.run(months: [thisMonth])
        let parked = try await repository.localCopy(assetId: "2026-09-01")
        XCTAssertEqual(parked?.failed, true)

        server.clearInjections()
        let requeued = try await engine.requeueFailed()
        XCTAssertEqual(requeued, 1)

        let report = await engine.run(months: [thisMonth])
        XCTAssertEqual(report.queued, 1, "only the parked file was re-queued")
        XCTAssertEqual(report.done, 1)
        let repaired = try await repository.localCopy(assetId: "2026-09-01")
        XCTAssertEqual(repaired?.state, .local)
    }

    // MARK: - A dead connection

    func testATunnelStopsTheRunToWaitForTheNetworkWithoutParkingAnything() async throws {
        try await prepare(count: 10)
        // Four files land, then the train goes underground: nothing reaches the server.
        server.inject(.transportError, forPathContaining: "/thumbnail", after: 8)

        let engine = engine(concurrency: 1)
        _ = try await engine.enqueue(months: [thisMonth])
        let report = await engine.run(months: [thisMonth])

        XCTAssertEqual(report.outcome, .waitingForNetwork)
        XCTAssertEqual(report.done, 4)
        XCTAssertEqual(report.failed, 0, "a dead connection is not the files' fault")
        XCTAssertTrue(report.reason?.contains("Waiting for the network") == true)

        let copies = try await database.writer.read { db in try LocalCopy.fetchAll(db) }
        XCTAssertFalse(copies.contains { $0.failed }, "nothing parked")
        XCTAssertTrue(copies.allSatisfy { $0.attempts == 0 }, "no attempt was counted")
        XCTAssertEqual(copies.filter { $0.state == .queued }.count, 6, "the rest stays queued")
        XCTAssertLessThanOrEqual(
            server.requests(matching: "/thumbnail").count, 8 + 3,
            "it stopped after a few dead requests instead of trying all six files three times"
        )

        let runs = try await repository.runs()
        XCTAssertEqual(runs.first?.outcome, .paused)
        let summary = try await repository.scopeSummaries().first { $0.key == thisMonth }
        XCTAssertEqual(summary?.isDownloading, true, "the month still has work queued")
        let scope = try await repository.scope(thisMonth)
        XCTAssertNil(scope?.lastSyncAt, "not synced while previews are still to come")
    }

    func testOutOfTheTunnelTheRunResumesWhereItStoppedAndCountsFromThere() async throws {
        try await prepare(count: 10)
        server.inject(.transportError, forPathContaining: "/thumbnail", after: 8)
        let engine = engine(concurrency: 1)
        _ = try await engine.enqueue(months: [thisMonth])
        _ = await engine.run(months: [thisMonth])

        server.clearInjections()
        server.resetRecording()
        let first = ProgressBox()
        let report = await engine.run(months: [thisMonth]) { first.record($0) }

        XCTAssertEqual(report.outcome, .finished)
        XCTAssertEqual(report.done, 6)
        XCTAssertEqual(server.requests(matching: "/thumbnail").count, 6 * 2, "nothing fetched twice")
        XCTAssertEqual(first.values.first?.done, 4, "progress starts at what is already here")
        XCTAssertEqual(first.values.first?.total, 10, "out of the whole month, not out of what is left")
        XCTAssertEqual(first.values.last?.done, 10)
        let summary = try await repository.scopeSummaries().first { $0.key == thisMonth }
        XCTAssertEqual(summary?.isFullyLocal, true)
        XCTAssertEqual(summary?.isDownloading, false)
    }

    func testABlipOnOneFileIsRetriedAndNeverCountsAgainstIt() async throws {
        try await prepare(count: 4)
        server.inject(.transportError, forPathContaining: "2026-09-01/thumbnail", times: 2)

        let engine = engine(concurrency: 1)
        _ = try await engine.enqueue(months: [thisMonth])
        let report = await engine.run(months: [thisMonth])

        XCTAssertEqual(report.outcome, .finished)
        XCTAssertEqual(report.done, 4)
        let copy = try await repository.localCopy(assetId: "2026-09-01")
        XCTAssertEqual(copy?.state, .local)
        XCTAssertEqual(copy?.attempts, 0)
    }

    func testStoppingARunCountsNoAttemptAgainstWhatWasInFlight() async throws {
        try await prepare(count: 10)
        let engine = engine(concurrency: 3)
        _ = try await engine.enqueue(months: [thisMonth])

        let box = CancelBox()
        box.task = Task {
            await engine.run(months: [thisMonth]) { progress in
                if progress.done >= 2 { box.task?.cancel() }
            }
        }
        _ = await box.task!.value

        let copies = try await database.writer.read { db in try LocalCopy.fetchAll(db) }
        XCTAssertTrue(copies.allSatisfy { $0.attempts == 0 && !$0.failed })
    }

    // MARK: - Storage guard

    func testARunThatCannotFitIsRefusedBeforeAnythingIsFetched() async throws {
        try await prepare(count: 200)
        // 1 GB reserve, 1.05 GB free: 200 photos at the default 280 KB need ~56 MB, which does
        // not fit in the 50 MB above the reserve.
        let tight = StubSpaceProvider(freeBytes: 1_123_741_824, capacityBytes: 16_000_000_000)
        let engine = engine(space: tight)

        _ = try await engine.enqueue(months: [thisMonth])
        let report = await engine.run(months: [thisMonth])

        XCTAssertEqual(report.outcome, .refusedForStorage)
        XCTAssertEqual(report.done, 0)
        XCTAssertEqual(server.requests(matching: "/thumbnail").count, 0, "nothing was fetched")
        XCTAssertNotNil(report.reason)

        let runs = try await repository.runs()
        XCTAssertEqual(runs.first?.outcome, .paused)
    }

    func testARunPausesWhenFreeSpaceDropsIntoTheReserve() async throws {
        try await prepare(count: 20)
        space.drop(to: 500_000_000, afterChecks: 6)

        let engine = engine(concurrency: 1)
        _ = try await engine.enqueue(months: [thisMonth])
        let report = await engine.run(months: [thisMonth])

        XCTAssertEqual(report.outcome, .pausedForStorage)
        XCTAssertGreaterThan(report.done, 0, "it got some of the way")
        XCTAssertLessThan(report.done, 20, "and then stopped")
        XCTAssertTrue(report.reason?.contains("reserve") == true)

        let left = try await database.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM localCopy WHERE state = 'queued' AND failed = 0") ?? 0
        }
        XCTAssertGreaterThan(left, 0, "the rest stays queued, ready to resume")
    }

    func testOutOfSpaceWritePausesImmediatelyWithoutParkingFilesOrLeavingOrphans() async throws {
        try await prepare(count: 10)
        // 3 full pairs = 6 writes succeed; the 7th write (preview of item 4) succeeds, then the
        // 8th write (thumbnail of item 4) hits ENOSPC — simulating a disk that fills up despite
        // the reserve estimate.
        let limiter = WriteLimitBox(failAfter: 7, error: CocoaError(.fileWriteOutOfSpace))
        var limitedStore = fileStore!
        limitedStore.writeOverride = { data, url in try limiter.write(data, to: url) }

        let limitedEngine = engine(concurrency: 1, fileStore: limitedStore)
        _ = try await limitedEngine.enqueue(months: [thisMonth])
        let report = await limitedEngine.run(months: [thisMonth])

        XCTAssertEqual(report.outcome, .pausedForStorage)
        XCTAssertEqual(report.done, 3)
        XCTAssertEqual(report.failed, 0, "disk full is not the files' fault: nothing gets parked")

        let copies = try await database.writer.read { db in try LocalCopy.fetchAll(db) }
        XCTAssertEqual(copies.filter { $0.state == .local }.count, 3)
        XCTAssertEqual(copies.filter { $0.state == .queued && !$0.failed }.count, 7)
        XCTAssertEqual(copies.filter { $0.state == .downloading }.count, 0, "nothing left stuck in downloading")
        XCTAssertFalse(copies.contains { $0.failed }, "no file parked as failed")
        XCTAssertTrue(copies.allSatisfy { $0.attempts == 0 }, "no retry attempts consumed")

        // The preview for item 4 succeeded before its thumbnail failed; it must be removed so no
        // untracked orphan stays on the full disk.
        XCTAssertFalse(
            fileStore.exists(assetId: "2026-09-03", month: thisMonth, size: .preview),
            "orphaned preview was cleaned up"
        )
        XCTAssertLessThanOrEqual(
            server.requests(matching: "/thumbnail").count, 8,
            "stopped immediately instead of retrying all remaining assets three times"
        )

        let scope = try await repository.scope(thisMonth)
        XCTAssertNil(scope?.lastSyncAt, "not stamped synced while previews remain queued")
        let summary = try await repository.scopeSummaries().first { $0.key == thisMonth }
        XCTAssertEqual(summary?.isPartiallyLocal, true)
        XCTAssertEqual(summary?.isFullyLocal, false)
        XCTAssertEqual(summary?.localCount, 3)
        XCTAssertEqual(summary?.queuedCount, 7)

        // Once space is freed, running the queue finishes the remaining 7 cleanly.
        server.resetRecording()
        let resumed = await engine(concurrency: 1).run(months: [thisMonth])
        XCTAssertEqual(resumed.outcome, .finished)
        XCTAssertEqual(resumed.done, 7)
        XCTAssertEqual(server.requests(matching: "/thumbnail").count, 7 * 2)
        let after = try await repository.scopeSummaries().first { $0.key == thisMonth }
        XCTAssertEqual(after?.isFullyLocal, true)
        XCTAssertEqual(after?.isPartiallyLocal, false)
    }

    func testZeroBytePreviewOnDiskIsReconciledBackToQueue() async throws {
        try await prepare(count: 3)
        let engine = engine()
        _ = try await engine.enqueue(months: [thisMonth])
        _ = await engine.run(months: [thisMonth])

        // Truncate one file to 0 bytes, as after an abrupt disk-full crash.
        let truncated = fileStore.url(assetId: "2026-09-01", month: thisMonth, size: .preview)
        try Data().write(to: truncated)

        let found = try await engine.reconcileLocal()

        XCTAssertEqual(found, 1)
        let summary = try await repository.scopeSummaries().first { $0.key == thisMonth }
        XCTAssertEqual(summary?.localCount, 2)
        XCTAssertEqual(summary?.queuedCount, 1)
        XCTAssertEqual(summary?.isPartiallyLocal, true)
    }

    func testStuckDownloadingCopiesCountAsQueuedAndPartiallyLocal() async throws {
        try await prepare(count: 5)
        let engine = engine()
        _ = try await engine.enqueue(months: [thisMonth])
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE localCopy SET state = 'local' WHERE assetId IN ('2026-09-00', '2026-09-01')"
            )
            try db.execute(
                sql: "UPDATE localCopy SET state = 'downloading' WHERE assetId IN ('2026-09-02', '2026-09-03', '2026-09-04')"
            )
        }

        let summary = try await repository.scopeSummaries().first { $0.key == thisMonth }
        XCTAssertEqual(summary?.localCount, 2)
        XCTAssertEqual(summary?.queuedCount, 3, "in-flight rows stuck in downloading must not vanish from the queue")
        XCTAssertEqual(summary?.isPartiallyLocal, true)
        XCTAssertEqual(summary?.isFullyLocal, false)
    }

    func testCancellingARunLeavesNothingStuckInDownloadingAndPersistsCancelledRun() async throws {
        try await prepare(count: 10)
        server.inject(.delay(0.15), forPathContaining: "/thumbnail")
        let engine = engine(concurrency: 3)
        _ = try await engine.enqueue(months: [thisMonth])

        let box = CancelBox()
        box.task = Task {
            await engine.run(months: [thisMonth]) { progress in
                if progress.done >= 2 { box.task?.cancel() }
            }
        }
        let report = await box.task!.value
        XCTAssertEqual(report.outcome, .cancelled)

        let copies = try await database.writer.read { db in try LocalCopy.fetchAll(db) }
        XCTAssertEqual(copies.filter { $0.state == .downloading }.count, 0, "cancelled siblings returned to queued")
        XCTAssertGreaterThan(copies.filter { $0.state == .queued && !$0.failed }.count, 0)

        let run = try await repository.runs().first
        XCTAssertEqual(run?.outcome, .cancelled, "run outcome was persisted despite task cancellation")
        XCTAssertNotNil(run?.finishedAt)
    }

    func testIsOutOfSpaceRecognizesDiskFullErrors() {
        XCTAssertTrue(DownloadEngine.isOutOfSpace(CocoaError(.fileWriteOutOfSpace)))
        XCTAssertTrue(DownloadEngine.isOutOfSpace(POSIXError(.ENOSPC)))
        XCTAssertTrue(DownloadEngine.isOutOfSpace(POSIXError(.EDQUOT)))
        let wrapped = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteUnknownError,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))]
        )
        XCTAssertTrue(DownloadEngine.isOutOfSpace(wrapped))
        XCTAssertTrue(DownloadEngine.isOutOfSpace(DatabaseError(resultCode: .SQLITE_FULL, message: "database or disk is full")))

        XCTAssertFalse(DownloadEngine.isOutOfSpace(CocoaError(.fileNoSuchFile)))
        XCTAssertFalse(DownloadEngine.isOutOfSpace(ImmichError.http(status: 500, path: "/api/assets/1/thumbnail", body: "")))
    }

    // MARK: - Wi-Fi

    func testTheWiFiOnlySwitchReachesTheRequest() async throws {
        try await prepare(count: 2)
        let engine = engine(previewsOverCellular: false)
        _ = try await engine.enqueue(months: [thisMonth])
        _ = await engine.run(months: [thisMonth])

        let downloads = server.requests(matching: "/thumbnail")
        XCTAssertFalse(downloads.isEmpty)
        XCTAssertTrue(downloads.allSatisfy { !$0.allowsCellularAccess })
    }

    // MARK: - Log

    func testTheLogGetsExactlyOneSummaryPerRunAndNoLinePerFile() async throws {
        try await prepare(count: 12)
        server.inject(.status(500), forPathContaining: "2026-09-03/thumbnail")

        let engine = engine(concurrency: 3)
        _ = try await engine.enqueue(months: [thisMonth])
        let report = await engine.run(months: [thisMonth])
        let runId = try XCTUnwrap(report.runId)

        let entries = try await repository.recentLog()
        let forRun = entries.filter { $0.runId == runId }
        XCTAssertEqual(forRun.filter(\.summary).count, 1, "exactly one summary line for the run")
        XCTAssertEqual(
            forRun.filter { !$0.summary }.count, 1,
            "only the one parked file got a line of its own"
        )
        XCTAssertTrue(forRun.filter { !$0.summary }.allSatisfy { $0.assetId != nil })
        XCTAssertLessThan(forRun.count, 12, "never one line per file")

        let summary = try XCTUnwrap(forRun.first(where: \.summary))
        XCTAssertTrue(summary.message.contains("11 of 12"))
        XCTAssertTrue(summary.message.contains("1 failed"))
    }

    func testTheLogIsBoundedToFiveHundredEntries() async throws {
        let stamp = now
        try await database.writer.write { db in
            for index in 0..<620 {
                var entry = LogEntry(at: stamp, level: .info, message: "line \(index)")
                try entry.insert(db)
            }
        }
        await repository.pruneLog()

        let entries = try await repository.recentLog(limit: 1_000)
        XCTAssertEqual(entries.count, 500)
        XCTAssertEqual(entries.first?.message, "line 619", "newest kept")
    }

    func testTheLogDropsEntriesOlderThanThirtyDays() async throws {
        let stamp = now
        let old = stamp.addingTimeInterval(-31 * 24 * 3_600)
        try await database.writer.write { db in
            var stale = LogEntry(at: old, level: .info, message: "ancient")
            try stale.insert(db)
            var fresh = LogEntry(at: stamp, level: .info, message: "recent")
            try fresh.insert(db)
        }
        await repository.pruneLog()

        let messages = try await repository.recentLog().map(\.message)
        XCTAssertEqual(messages, ["recent"])
    }
}
