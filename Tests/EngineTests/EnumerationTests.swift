import XCTest
import GRDB
@testable import FastCulli

final class EnumerationTests: EngineTestCase {

    private func makeEnumerator(pageSize: Int = 1000) -> Enumerator {
        Enumerator(
            client: client(),
            database: database,
            repository: repository,
            dateSource: dateSource,
            pageSize: pageSize
        )
    }

    // MARK: - Enumeration

    func testCountsThenWalksEveryPageWithoutChangingTheFilter() async throws {
        seedAssets(month: thisMonth, count: 2_500)
        try await pick([thisMonth])

        let result = try await makeEnumerator().enumerate(thisMonth)

        XCTAssertEqual(result.serverCount, 2_500)
        XCTAssertEqual(result.seen, 2_500)
        XCTAssertEqual(result.added, 2_500)
        XCTAssertEqual(result.pages, 3, "2500 assets at size 1000 is three pages")

        let statistics = server.requests(matching: "/api/search/statistics")
        XCTAssertEqual(statistics.count, 1, "counted once, before enumerating")

        let searches = server.requests(matching: "/api/search/metadata")
        XCTAssertEqual(searches.count, 3)
        let filters = searches.map { ($0.bodyJSON?["filter"] as? [String: Any]).map { NSDictionary(dictionary: $0) } }
        XCTAssertEqual(filters[0], filters[1], "the filter must not change mid-pagination")
        XCTAssertEqual(filters[1], filters[2])
        XCTAssertNil(searches[0].bodyJSON?["cursor"], "first page carries no cursor")
        XCTAssertNotNil(searches[1].bodyJSON?["cursor"])
        XCTAssertEqual(searches[0].bodyJSON?["size"] as? Int, 1_000)

        let assets = try await repository.assets(in: thisMonth)
        XCTAssertEqual(assets.count, 2_500)
        XCTAssertEqual(assets.first?.scopeMonth, thisMonth.string)
        XCTAssertNil(assets.first?.favoriteAtSync, "favoriteAtSync is the download-time snapshot, not an enumeration one")

        let scope = try await repository.scope(thisMonth)
        XCTAssertEqual(scope?.serverCount, 2_500)
        XCTAssertNotNil(scope?.enumeratedAt)
    }

    /// A re-check walks only what changed, but the month's count is still the whole month.
    /// Counting the changes instead wrote "0 photos" onto a month of 632 on a real phone, and
    /// the ribbon drew it as an empty sliver.
    func testAReCheckKeepsTheWholeMonthsCount() async throws {
        seedAssets(month: thisMonth, count: 7)
        try await pick([thisMonth])
        _ = try await makeEnumerator().enumerate(thisMonth)
        server.resetRecording()

        let result = try await makeEnumerator().enumerate(thisMonth, updatedAfter: now)

        XCTAssertEqual(result.serverCount, 7, "the whole month, not the changes")
        XCTAssertLessThan(result.seen, 7, "only what changed since the cutoff was walked")
        let scope = try await repository.scope(thisMonth)
        XCTAssertEqual(scope?.serverCount, 7)

        let counted = server.requests(matching: "/api/search/statistics")
        XCTAssertEqual(counted.count, 1)
        let filter = counted.first?.bodyJSON?["filter"] as? [String: Any]
        XCTAssertNil(filter?["updatedAt"], "the count ignores the re-check's cutoff")
        let walked = server.requests(matching: "/api/search/metadata")
        let walkFilter = walked.first?.bodyJSON?["filter"] as? [String: Any]
        XCTAssertNotNil(walkFilter?["updatedAt"], "the walk keeps it")
    }

    func testTheFilterAsksForStillsOnTheTimelineInsideTheMonth() async throws {
        seedAssets(month: thisMonth, count: 3)
        try await pick([thisMonth])
        _ = try await makeEnumerator().enumerate(thisMonth)

        let body = try XCTUnwrap(server.requests(matching: "/api/search/metadata").first?.bodyJSON)
        let filter = try XCTUnwrap(body["filter"] as? [String: Any])
        XCTAssertEqual((filter["takenAt"] as? [String: Any])?["gte"] as? String, "2026-09-01T00:00:00.000Z")
        XCTAssertEqual((filter["takenAt"] as? [String: Any])?["lt"] as? String, "2026-10-01T00:00:00.000Z")
        XCTAssertEqual((filter["type"] as? [String: Any])?["eq"] as? String, "IMAGE")
        XCTAssertNotNil(filter["visibility"])
        XCTAssertEqual((body["orderBy"] as? [String: Any])?["field"] as? String, "fileCreatedAt")
        XCTAssertEqual(body["withExif"] as? Bool, false)
    }

    func testVideosAndArchivedAssetsNeverArrive() async throws {
        seedAssets(month: thisMonth, count: 2)
        server.seed([
            FakeImmichServer.FakeAsset(
                id: "a-video",
                fileCreatedAt: thisMonth.startUTC.addingTimeInterval(7200),
                type: "VIDEO"
            ),
            FakeImmichServer.FakeAsset(
                id: "an-archived-photo",
                fileCreatedAt: thisMonth.startUTC.addingTimeInterval(7200),
                visibility: "archive"
            ),
        ])
        try await pick([thisMonth])

        let result = try await makeEnumerator().enumerate(thisMonth)

        XCTAssertEqual(result.seen, 2)
        let ids = try await repository.assets(in: thisMonth).map(\.id)
        XCTAssertFalse(ids.contains("a-video"))
        XCTAssertFalse(ids.contains("an-archived-photo"))
    }

    func testAssetsOutsideTheMonthAreNotInTheScope() async throws {
        seedAssets(month: thisMonth, count: 2)
        seedAssets(month: lastMonth, count: 5)
        try await pick([thisMonth, lastMonth])

        let september = try await makeEnumerator().enumerate(thisMonth)
        let august = try await makeEnumerator().enumerate(lastMonth)

        XCTAssertEqual(september.seen, 2)
        XCTAssertEqual(august.seen, 5)
        let septemberAssets = try await repository.assets(in: thisMonth)
        let augustAssets = try await repository.assets(in: lastMonth)
        XCTAssertEqual(septemberAssets.count, 2)
        XCTAssertEqual(augustAssets.count, 5)
    }

    func testAnAssetThatDisappearedIsMarkedNotDeleted() async throws {
        seedAssets(month: thisMonth, count: 4)
        try await pick([thisMonth])
        _ = try await makeEnumerator().enumerate(thisMonth)

        server.removeAsset(id: "2026-09-01")
        let second = try await makeEnumerator().enumerate(thisMonth)

        XCTAssertEqual(second.seen, 3)
        XCTAssertEqual(second.markedMissing, 1)
        let assets = try await repository.assets(in: thisMonth)
        XCTAssertEqual(assets.count, 4, "the row stays: verdicts and log hang off it")
        XCTAssertNotNil(assets.first { $0.id == "2026-09-01" }?.missingSince)
        XCTAssertNil(assets.first { $0.id == "2026-09-00" }?.missingSince)
    }

    func testReEnumerationTracksTheServerFavouriteFlag() async throws {
        seedAssets(month: thisMonth, count: 3)
        try await pick([thisMonth])
        _ = try await makeEnumerator().enumerate(thisMonth)
        var stored = try await repository.asset(id: "2026-09-00")
        XCTAssertEqual(stored?.serverFavorite, false)

        server.serverChange(id: "2026-09-00", isFavorite: true, at: now)
        _ = try await makeEnumerator().enumerate(thisMonth)

        stored = try await repository.asset(id: "2026-09-00")
        XCTAssertEqual(stored?.serverFavorite, true)
    }

    func testEnumerationFallsBackWhenTheServerRejectsTheVisibilityFilter() async throws {
        seedAssets(month: thisMonth, count: 3)
        try await pick([thisMonth])
        server.inject(.status(400), forPathContaining: "/api/search/statistics", times: 1)

        let result = try await makeEnumerator().enumerate(thisMonth)

        XCTAssertEqual(result.seen, 3)
        let searches = server.requests(matching: "/api/search/metadata")
        XCTAssertNil(
            (searches.first?.bodyJSON?["filter"] as? [String: Any])?["visibility"],
            "after the fallback the visibility filter is dropped"
        )
        let log = try await repository.recentLog()
        XCTAssertTrue(log.contains { $0.message.contains("visibility filter") })
    }

    // MARK: - Estimate

    func testEstimateUsesTheDefaultConstantUntilDownloadsMeasureIt() async throws {
        seedAssets(month: thisMonth, count: 100)
        try await pick([thisMonth])
        _ = try await makeEnumerator().enumerate(thisMonth)

        let summaries = try await repository.scopeSummaries()
        let samples = try await repository.sizeSamples()
        let estimate = Estimator.estimate(assetCount: summaries[0].countForEstimate, samples: samples)

        XCTAssertEqual(estimate.assetCount, 100)
        XCTAssertEqual(estimate.bytes, 100 * (250 * 1024 + 30 * 1024))
        XCTAssertFalse(estimate.measured)
    }

    func testEstimateSwitchesToMeasuredSizesOnceEnoughFilesCameDown() async throws {
        try await database.writer.write { db in
            try SizeSamples(
                id: 1,
                previewCount: 40,
                previewBytes: 40 * 180_000,
                thumbnailCount: 40,
                thumbnailBytes: 40 * 12_000
            ).save(db)
        }

        let samples = try await repository.sizeSamples()
        let estimate = Estimator.estimate(assetCount: 200, samples: samples)

        XCTAssertTrue(estimate.measured)
        XCTAssertEqual(estimate.bytes, 200 * (180_000 + 12_000))
    }

    func testStorageWarningFiresWhenTheWindowWouldEatTheReserve() async throws {
        // 16 GB phone with 2 GB free: the reserve is 1 GB, so only 1 GB is usable.
        let tight = StubSpaceProvider(freeBytes: 2_000_000_000, capacityBytes: 16_000_000_000)
        let samples = try await repository.sizeSamples()

        let comfortable = StorageAssessment(
            estimateBytes: Estimator.estimate(assetCount: 1_000, samples: samples).bytes,
            space: tight
        )
        XCTAssertTrue(comfortable.fits, "1000 photos is about 274 MB")

        let greedy = StorageAssessment(
            estimateBytes: Estimator.estimate(assetCount: 8_000, samples: samples).bytes,
            space: tight
        )
        XCTAssertFalse(greedy.fits)
        XCTAssertGreaterThan(greedy.shortfallBytes, 0)
    }
}
