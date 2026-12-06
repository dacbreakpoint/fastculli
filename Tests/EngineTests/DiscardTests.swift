import XCTest
import GRDB
@testable import FastCulli

final class DiscardTests: EngineTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        guardAgainstUnjustifiedUnfavourites()
    }

    private func discarder() -> DiscardEngine {
        DiscardEngine(
            database: database, repository: repository, fileStore: fileStore, dateSource: dateSource
        )
    }

    private func pushEngine() -> PushEngine {
        PushEngine(client: client(), database: database, repository: repository, dateSource: dateSource)
    }

    @discardableResult
    private func sync(months: [MonthKey], count: Int, favouriteEvery: Int? = nil) async throws -> [MonthKey] {
        for month in months {
            seedAssets(month: month, count: count, favouriteEvery: favouriteEvery)
        }
        try await pick(months)
        let enumerator = Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        )
        for month in months { _ = try await enumerator.enumerate(month) }
        let engine = DownloadEngine(
            client: client(),
            database: database,
            repository: repository,
            fileStore: fileStore,
            space: space,
            dateSource: dateSource,
            backoff: { _ in }
        )
        _ = try await engine.enqueue(months: months)
        _ = await engine.run(months: months)
        return months
    }

    private func decide(_ id: String, _ value: VerdictValue) async throws {
        let stamp = now
        try await database.writer.write { db in
            try Verdict(assetId: id, value: value, decidedAt: stamp, push: .pending).save(db)
        }
    }

    // MARK: - Discard

    func testDiscardDeletesTheFilesAndKeepsEverythingElse() async throws {
        try await sync(months: [thisMonth], count: 6)
        try await decide("2026-09-01", .favourite)
        _ = await pushEngine().push(months: [thisMonth])
        let runsBefore = try await repository.runs().count
        XCTAssertGreaterThan(fileStore.bytes(inMonth: thisMonth), 0)

        let outcome = try await discarder().discard(thisMonth)

        guard case .discarded(let bytes, let files) = outcome else {
            return XCTFail("expected a discard, got \(outcome)")
        }
        XCTAssertEqual(files, 6)
        XCTAssertEqual(bytes, 6 * 46_000)
        XCTAssertEqual(fileStore.bytes(inMonth: thisMonth), 0)
        XCTAssertFalse(fileStore.exists(assetId: "2026-09-00", month: thisMonth, size: .preview))
        XCTAssertFalse(fileStore.exists(assetId: "2026-09-00", month: thisMonth, size: .thumbnail))

        // Kept: Assets, Verdicts, SyncRuns, LogEntries.
        let assets = try await repository.assets(in: thisMonth)
        XCTAssertEqual(assets.count, 6)
        let verdict = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertEqual(verdict?.value, .favourite)
        XCTAssertEqual(verdict?.push, .pushed)
        let runsAfter = try await repository.runs().count
        XCTAssertGreaterThan(runsAfter, runsBefore)

        let copies = try await database.writer.read { db in try LocalCopy.fetchAll(db) }
        XCTAssertEqual(copies.count, 6)
        XCTAssertTrue(copies.allSatisfy { $0.state == .discarded })

        let scope = try await repository.scope(thisMonth)
        XCTAssertNotNil(scope, "the Scope stays: it is only a download intent")
        XCTAssertNil(scope?.discardingSince, "the removal is over")
        XCTAssertNil(scope?.discardRequestedAt)
    }

    func testTheGridStopsShowingADiscardedMonth() async throws {
        try await sync(months: [thisMonth], count: 4)
        let localBefore = try await repository.photos(in: [thisMonth], localOnly: true)
        XCTAssertEqual(localBefore.count, 4)

        _ = try await discarder().discard(thisMonth)

        let photos = try await repository.photos(in: [thisMonth], localOnly: true)
        XCTAssertTrue(photos.isEmpty, "the grid and the Cull tab both read local-only")
        let all = try await repository.photos(in: [thisMonth])
        XCTAssertEqual(all.count, 4, "but the metadata is still there to re-download")
    }

    func testDiscardIsBlockedWhileTheMonthStillHoldsDecisions() async throws {
        try await sync(months: [thisMonth], count: 5)
        try await decide("2026-09-02", .favourite)

        let outcome = try await discarder().discard(thisMonth)

        XCTAssertEqual(outcome, .blocked(pending: 1))
        XCTAssertGreaterThan(fileStore.bytes(inMonth: thisMonth), 0, "nothing was deleted")
        let scope = try await repository.scope(thisMonth)
        XCTAssertEqual(scope?.discardRequestedAt, now, "the request is written down for after the push")
        let summary = try await repository.scopeSummaries().first { $0.key == thisMonth }
        XCTAssertEqual(summary?.removalWaitsForPush, true)

        let log = try await repository.recentLog()
        XCTAssertTrue(log.contains { $0.message.contains("removing previews blocked") })
    }

    func testPushThenDiscardGoesThrough() async throws {
        try await sync(months: [thisMonth], count: 5)
        try await decide("2026-09-02", .favourite)
        let blocked = try await discarder().discard(thisMonth)
        XCTAssertEqual(blocked, .blocked(pending: 1))

        _ = await pushEngine().push(months: [thisMonth])
        let outcome = try await discarder().discard(thisMonth)

        guard case .discarded = outcome else { return XCTFail("expected a discard, got \(outcome)") }
        XCTAssertEqual(fileStore.bytes(inMonth: thisMonth), 0)
    }

    func testDiscardingATwiceDiscardedMonthIsANoOp() async throws {
        try await sync(months: [thisMonth], count: 3)
        _ = try await discarder().discard(thisMonth)

        let second = try await discarder().discard(thisMonth)
        XCTAssertEqual(second, .nothingToDo)
    }

    // MARK: - A blocked discard finishes itself

    func testASuccessfulPushFinishesABlockedDiscardOnItsOwn() async throws {
        try await sync(months: [thisMonth, lastMonth], count: 4)
        try await decide("2026-08-01", .favourite)
        let blocked = try await discarder().discard(lastMonth)
        XCTAssertEqual(blocked, .blocked(pending: 1))
        let blockedScope = try await repository.scope(lastMonth)
        XCTAssertNotNil(blockedScope?.discardRequestedAt)

        let report = await pushEngine().push(months: [thisMonth, lastMonth])
        XCTAssertEqual(report.outcome, .pushed)

        let discarded = try await discarder().discardBlockedScopes()

        XCTAssertEqual(discarded.map(\.string), ["2026-08"])
        XCTAssertEqual(fileStore.bytes(inMonth: lastMonth), 0)
        let verdict = try await repository.verdict(assetId: "2026-08-01")
        XCTAssertEqual(verdict?.push, .pushed, "the decision survived the whole round trip")
        let scope = try await repository.scope(lastMonth)
        XCTAssertNil(scope?.discardRequestedAt, "nothing waits any more")
    }

    func testADiscardedMonthDownloadsAgainWithoutBeingWalkedAgain() async throws {
        try await sync(months: [thisMonth, lastMonth], count: 4)
        _ = try await discarder().discard(lastMonth)
        XCTAssertEqual(fileStore.bytes(inMonth: lastMonth), 0)

        let engine = DownloadEngine(
            client: client(),
            database: database,
            repository: repository,
            fileStore: fileStore,
            space: space,
            dateSource: dateSource,
            backoff: { _ in }
        )
        // "Download again" is the one caller that asks for discarded copies back.
        let queued = try await engine.enqueue(months: [lastMonth], includingDiscarded: true)

        XCTAssertEqual(queued, 4, "a discarded copy is queued again, not forgotten")
        _ = await engine.run(months: [lastMonth])
        XCTAssertGreaterThan(fileStore.bytes(inMonth: lastMonth), 0)
    }

    func testDownloadingAgainTakesBackARemovalThatWaitedForAPush() async throws {
        try await sync(months: [thisMonth], count: 3)
        try await decide("2026-09-01", .favourite)
        _ = try await discarder().discard(thisMonth)

        let engine = DownloadEngine(
            client: client(), database: database, repository: repository, fileStore: fileStore,
            space: space, dateSource: dateSource, backoff: { _ in }
        )
        _ = try await engine.enqueue(months: [thisMonth], includingDiscarded: true)

        let scope = try await repository.scope(thisMonth)
        XCTAssertNil(scope?.discardRequestedAt, "asking for the previews back cancels the removal")
        _ = await pushEngine().push(months: [thisMonth])
        let discarded = try await discarder().discardBlockedScopes()
        XCTAssertEqual(discarded, [], "so the push does not take them away again")
        XCTAssertGreaterThan(fileStore.bytes(inMonth: thisMonth), 0)
    }

    // MARK: - A removal cut short

    func testARemovalTheAppDiedInFinishesAtTheNextLaunch() async throws {
        try await sync(months: [thisMonth, lastMonth], count: 4)
        // The app died after deleting the files and before writing the copies down.
        let stamp = now
        let month = lastMonth.string
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE scope SET discardingSince = ? WHERE month = ?",
                arguments: [stamp, month]
            )
        }
        _ = try fileStore.discardMonth(lastMonth)
        let before = try await repository.scopeSummaries().first { $0.key == lastMonth }
        XCTAssertEqual(before?.isRemoving, true)
        XCTAssertEqual(before?.localCount, 4, "the copies still claim files that are gone")

        let finished = try await discarder().finishInterruptedDiscards()

        XCTAssertEqual(finished, [lastMonth])
        let after = try await repository.scopeSummaries().first { $0.key == lastMonth }
        XCTAssertEqual(after?.isRemoving, false)
        XCTAssertEqual(after?.localCount, 0)
        let copies = try await database.writer.read { db in
            try LocalCopy.filter(sql: "assetId LIKE '2026-08-%'").fetchAll(db)
        }
        XCTAssertTrue(copies.allSatisfy { $0.state == .discarded }, "nothing is queued to come back")
        XCTAssertGreaterThan(fileStore.bytes(inMonth: thisMonth), 0, "the other month is untouched")

        let again = try await discarder().finishInterruptedDiscards()
        XCTAssertEqual(again, [], "a second launch has nothing to finish")
    }

    func testARemovalLeftHalfWayWaitsForThePushOnceTheMonthHoldsDecisionsAgain() async throws {
        try await sync(months: [thisMonth], count: 3)
        // The removal stopped half way, and the user went on culling the month afterwards.
        try await decide("2026-09-02", .favourite)
        let stamp = now
        let month = thisMonth.string
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE scope SET discardingSince = ? WHERE month = ?",
                arguments: [stamp, month]
            )
        }

        let finished = try await discarder().finishInterruptedDiscards()

        XCTAssertEqual(finished, [], "nothing is removed blind while a decision is still to push")
        XCTAssertGreaterThan(fileStore.bytes(inMonth: thisMonth), 0)
        let scope = try await repository.scope(thisMonth)
        XCTAssertNil(scope?.discardingSince, "nothing is under way any more")
        XCTAssertNotNil(scope?.discardRequestedAt, "the removal waits for the push instead")
        let verdict = try await repository.verdict(assetId: "2026-09-02")
        XCTAssertEqual(verdict?.push, .pending)

        _ = await pushEngine().push(months: [thisMonth])
        let discarded = try await discarder().discardBlockedScopes()
        XCTAssertEqual(discarded, [thisMonth], "the confirmed push finishes it")
        XCTAssertEqual(fileStore.bytes(inMonth: thisMonth), 0)
    }

    func testDownloadingAgainTakesBackARemovalLeftHalfWay() async throws {
        try await sync(months: [thisMonth], count: 3)
        let stamp = now
        let month = thisMonth.string
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE scope SET discardingSince = ? WHERE month = ?",
                arguments: [stamp, month]
            )
        }

        _ = try await DownloadEngine(
            client: client(), database: database, repository: repository, fileStore: fileStore,
            space: space, dateSource: dateSource, backoff: { _ in }
        ).enqueue(months: [thisMonth], includingDiscarded: true)

        let scope = try await repository.scope(thisMonth)
        XCTAssertNil(scope?.discardingSince, "the next launch has nothing to finish")
        let finished = try await discarder().finishInterruptedDiscards()
        XCTAssertEqual(finished, [])
        XCTAssertGreaterThan(fileStore.bytes(inMonth: thisMonth), 0)
    }

    func testAFinishedPushLetsGoOnlyOfTheMonthsItMayTouch() async throws {
        try await sync(months: [thisMonth, lastMonth], count: 2)
        try await decide("2026-09-01", .favourite)
        try await decide("2026-08-01", .favourite)
        _ = try await discarder().discard(thisMonth)
        _ = try await discarder().discard(lastMonth)
        _ = await pushEngine().push(months: [thisMonth, lastMonth])

        let discarded = try await discarder().discardBlockedScopes(only: [lastMonth])

        XCTAssertEqual(discarded, [lastMonth])
        XCTAssertGreaterThan(fileStore.bytes(inMonth: thisMonth), 0, "a month a download works on keeps its previews")
        let kept = try await repository.scope(thisMonth)
        XCTAssertNotNil(kept?.discardRequestedAt, "and its request, for the next push")
    }

    // MARK: - Storage screen

    func testTheStorageReportMeasuresWhatIsActuallyOnDisk() async throws {
        try await sync(months: [thisMonth, lastMonth], count: 3)

        let report = try await discarder().storageReport()

        XCTAssertEqual(report.map(\.month.string), ["2026-09", "2026-08"], "newest first")
        XCTAssertEqual(report[0].bytes, 3 * 46_000)
        XCTAssertEqual(report.reduce(0) { $0 + $1.bytes }, 6 * 46_000)

        _ = try await discarder().discard(lastMonth)
        let after = try await discarder().storageReport()
        XCTAssertEqual(after.map(\.month.string), ["2026-09"], "an empty month drops off the list")
    }
}
