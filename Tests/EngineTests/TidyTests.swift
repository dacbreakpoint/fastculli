import XCTest
import GRDB
@testable import FastCulli

/// Tidying up: a month that is fully looked at and fully pushed gives its previews back, and
/// nothing else about it changes. Through the fake server, with real files and real GRDB.
@MainActor
final class TidyTests: EngineTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        guardAgainstUnjustifiedUnfavourites()
    }

    private func discarder() -> DiscardEngine {
        DiscardEngine(
            database: database, repository: repository, fileStore: fileStore, dateSource: dateSource
        )
    }

    private func tidyEngine() -> TidyEngine {
        TidyEngine(repository: repository, discarder: discarder())
    }

    private func pushEngine() -> PushEngine {
        PushEngine(client: client(), database: database, repository: repository, dateSource: dateSource)
    }

    /// Seed, pick, walk and download `count` photos in each month.
    private func sync(months: [MonthKey], count: Int) async throws {
        for month in months {
            seedAssets(month: month, count: count)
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
    }

    /// Look at every photo of the month, hearting every third one.
    private func cullEverything(in month: MonthKey, heartEvery: Int = 3) async throws {
        let assets = try await repository.assets(in: month).sorted { $0.id < $1.id }
        let stamp = now
        try await database.writer.write { db in
            for (index, asset) in assets.enumerated() {
                var asset = asset
                asset.reviewedAt = stamp
                try asset.update(db)
                if index % heartEvery == 0 {
                    try Verdict(assetId: asset.id, value: .favourite, decidedAt: stamp, push: .pending).save(db)
                }
            }
        }
    }

    func testADoneMonthGivesItsPreviewsBackAndKeepsEverythingElse() async throws {
        try await sync(months: [lastMonth], count: 6)
        try await cullEverything(in: lastMonth)
        let report = await pushEngine().push(months: [lastMonth])
        XCTAssertEqual(report.outcome, .pushed)
        XCTAssertGreaterThan(fileStore.bytes(inMonth: lastMonth), 0)

        let tidied = try await tidyEngine().tidy()

        XCTAssertEqual(tidied.map(\.string), ["2026-08"])
        XCTAssertEqual(fileStore.bytes(inMonth: lastMonth), 0)

        let summary = try await repository.scopeSummaries().first { $0.key == lastMonth }
        XCTAssertEqual(summary?.localCount, 0)
        XCTAssertEqual(summary?.assetCount, 6, "the Assets stay")
        XCTAssertEqual(summary?.reviewedCount, 6, "the reviewed marks stay, so the ribbon keeps its fill")
        XCTAssertEqual(summary?.favouriteCount, 2, "the hearts stay")
        XCTAssertTrue(summary?.isGone ?? false)
        let verdict = try await repository.verdict(assetId: "2026-08-00")
        XCTAssertEqual(verdict?.push, .pushed)

        let log = try await repository.recentLog()
        XCTAssertTrue(
            log.contains { $0.message.contains("Tidied up: previews of August 2026 removed") },
            "one summary line names the month and the space"
        )
    }

    func testAMonthWithAVerdictStillToPushIsNotTouched() async throws {
        try await sync(months: [lastMonth], count: 5)
        try await cullEverything(in: lastMonth)
        let bytesBefore = fileStore.bytes(inMonth: lastMonth)

        let tidied = try await tidyEngine().tidy()

        XCTAssertEqual(tidied, [], "nothing goes while a verdict is not on Immich yet")
        XCTAssertEqual(fileStore.bytes(inMonth: lastMonth), bytesBefore)
        let scope = try await repository.scope(lastMonth)
        XCTAssertNil(scope?.discardRequestedAt, "tidying up never asks for a removal that waits; it simply leaves the month alone")
    }

    func testAMonthOnlyHalfLookedAtIsNotTouched() async throws {
        try await sync(months: [thisMonth], count: 4)
        let assets = try await repository.assets(in: thisMonth).sorted { $0.id < $1.id }
        let stamp = now
        try await database.writer.write { db in
            for asset in assets.prefix(2) {
                var asset = asset
                asset.reviewedAt = stamp
                try asset.update(db)
            }
        }

        let tidied = try await tidyEngine().tidy()

        XCTAssertEqual(tidied, [])
        XCTAssertGreaterThan(fileStore.bytes(inMonth: thisMonth), 0)
    }

    func testEveryDoneMonthGoesAndTheHalfCulledOneStays() async throws {
        try await sync(months: [thisMonth, lastMonth], count: 4)
        try await cullEverything(in: lastMonth)
        _ = await pushEngine().push(months: [thisMonth, lastMonth])

        let tidied = try await tidyEngine().tidy()

        XCTAssertEqual(tidied.map(\.string), ["2026-08"])
        XCTAssertEqual(fileStore.bytes(inMonth: lastMonth), 0)
        XCTAssertGreaterThan(fileStore.bytes(inMonth: thisMonth), 0, "September was never looked at")
    }

    func testAPushThatFailedLeavesTheMonthAloneAndItsPreviewsWhereTheyAre() async throws {
        try await sync(months: [lastMonth], count: 4)
        try await cullEverything(in: lastMonth, heartEvery: 1)
        let bytesBefore = fileStore.bytes(inMonth: lastMonth)

        server.inject(.transportError, forPathContaining: "/api/assets", method: "PUT", exactPath: true)
        let report = await pushEngine().push(months: [lastMonth])
        XCTAssertEqual(report.outcome, .failed)

        let tidied = try await tidyEngine().tidy()

        XCTAssertEqual(tidied, [], "a month whose hearts never reached Immich is not done")
        XCTAssertEqual(fileStore.bytes(inMonth: lastMonth), bytesBefore, "and its previews stay")
    }

    func testATidiedMonthIsNotDownloadedAgainByASyncButItsNewPhotosAre() async throws {
        try await sync(months: [thisMonth], count: 4)
        try await cullEverything(in: thisMonth)
        _ = await pushEngine().push(months: [thisMonth])
        let tidied = try await tidyEngine().tidy()
        XCTAssertEqual(tidied.map(\.string), ["2026-09"])

        let enumerator = Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        )
        let engine = DownloadEngine(
            client: client(),
            database: database,
            repository: repository,
            fileStore: fileStore,
            space: space,
            dateSource: dateSource,
            backoff: { _ in }
        )

        // What an automatic sync does: ask for the changes, then queue whatever that turned up.
        _ = try await enumerator.enumerate(thisMonth, updatedAfter: now)
        server.resetRecording()
        let requeued = try await engine.enqueue(months: [thisMonth])
        XCTAssertEqual(requeued, 0, "a month the user let go of does not come back by itself")
        _ = await engine.run(months: [thisMonth])
        XCTAssertEqual(server.requests(matching: "/thumbnail").count, 0)
        XCTAssertEqual(fileStore.bytes(inMonth: thisMonth), 0)

        // A photo taken since then is new, so it does come down.
        let later = now.addingTimeInterval(600)
        server.seed([
            FakeImmichServer.FakeAsset(
                id: "2026-09-new",
                fileCreatedAt: thisMonth.startUTC.addingTimeInterval(86_400),
                updatedAt: later,
                previewByteTarget: 40_000,
                thumbnailByteTarget: 6_000
            ),
        ])
        _ = try await enumerator.enumerate(thisMonth, updatedAfter: now)

        let queuedAgain = try await engine.enqueue(months: [thisMonth])
        XCTAssertEqual(queuedAgain, 1, "only the new photo")
    }

    func testAPhotoThatLeftTheServerBeforeItsPreviewArrivedDoesNotHoldTheMonthOpen() async throws {
        seedAssets(month: lastMonth, count: 3)
        try await pick([lastMonth])
        let enumerator = Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        )
        _ = try await enumerator.enumerate(lastMonth)

        // Deleted in the Immich app between the walk and the download: its preview 404s.
        server.removeAsset(id: "2026-08-01")

        let engine = DownloadEngine(
            client: client(),
            database: database,
            repository: repository,
            fileStore: fileStore,
            space: space,
            dateSource: dateSource,
            backoff: { _ in }
        )
        _ = try await engine.enqueue(months: [lastMonth])
        _ = await engine.run(months: [lastMonth])

        let gone = try await repository.asset(id: "2026-08-01")
        XCTAssertNotNil(gone?.missingSince, "the app writes down that it is no longer there")

        // Look at the two that arrived: that is everything the month can still show.
        let stamp = now
        try await database.writer.write { db in
            for id in ["2026-08-00", "2026-08-02"] {
                guard var asset = try Asset.fetchOne(db, key: id) else { continue }
                asset.reviewedAt = stamp
                try asset.update(db)
                try Verdict(assetId: id, value: .favourite, decidedAt: stamp, push: .pending).save(db)
            }
        }
        let summary = try await repository.scopeSummaries().first { $0.key == lastMonth }
        XCTAssertTrue(summary?.isFullyLookedAt ?? false, "two of two reviewable photos")

        _ = await pushEngine().push(months: [lastMonth])
        let tidied = try await tidyEngine().tidy()

        XCTAssertEqual(tidied.map(\.string), ["2026-08"], "the month can finish and go")
        XCTAssertEqual(fileStore.bytes(inMonth: lastMonth), 0)
    }

    func testAMonthWhoseCulledPhotoWasDeletedOnTheServerStillFinishesAndGoes() async throws {
        try await sync(months: [lastMonth], count: 3)
        try await cullEverything(in: lastMonth, heartEvery: 1)

        // One of the three is deleted in the Immich app before the push reaches it.
        server.removeAsset(id: "2026-08-01")

        let report = await pushEngine().push(months: [lastMonth])
        XCTAssertEqual(report.outcome, .pushed)
        XCTAssertEqual(report.mismatches, 0, "the photo that has gone is not a mismatch")

        let after = try await repository.scopeSummaries().first { $0.key == lastMonth }
        XCTAssertEqual(after?.pendingCount, 0, "no verdict is left pending on a photo nobody has")
        XCTAssertTrue(after?.isDone ?? false)

        let tidied = try await tidyEngine().tidy()

        XCTAssertEqual(tidied.map(\.string), ["2026-08"], "so the month can go")
        XCTAssertEqual(fileStore.bytes(inMonth: lastMonth), 0)
    }

    func testTidyingUpWithNothingDoneWritesNoLogLine() async throws {
        try await sync(months: [thisMonth], count: 3)
        let before = try await repository.recentLog().count

        let tidied = try await tidyEngine().tidy()

        XCTAssertEqual(tidied, [])
        let after = try await repository.recentLog().count
        XCTAssertEqual(after, before)
    }
}
