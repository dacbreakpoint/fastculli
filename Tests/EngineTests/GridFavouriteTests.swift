import GRDB
import XCTest
@testable import FastCulli

/// Changing a heart from the Grid, through the same seam as everything else.
///
/// The Grid writes Verdicts and nothing else, so the safety story does not change just because the
/// decision was made from a thumbnail instead of from the viewer: the fake fails the test on a
/// forbidden endpoint, and on any `isFavorite: false` for an id with no local `notFavourite`.
final class GridFavouriteTests: EngineTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        guardAgainstUnjustifiedUnfavourites()
    }

    /// Six photos in this month; `-00` and `-03` are already favourites on the server.
    private func sync() async throws {
        seedAssets(month: thisMonth, count: 6, favouriteEvery: 3)
        try await pick([thisMonth])
        let enumerator = Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        )
        _ = try await enumerator.enumerate(thisMonth)
        let engine = DownloadEngine(
            client: client(),
            database: database,
            repository: repository,
            fileStore: fileStore,
            space: space,
            dateSource: dateSource,
            backoff: { _ in }
        )
        _ = try await engine.enqueue(months: [thisMonth])
        _ = await engine.run(months: [thisMonth])
    }

    private func verdict(_ id: String) async throws -> VerdictValue? {
        try await repository.verdict(assetId: id)?.value
    }

    func testTheGridsHeartWritesTheSameVerdictsTheViewerWould() async throws {
        try await sync()

        // A plain photo becomes a favourite.
        try await verdictBook.toggleFavourite("2026-09-01")
        let afterFavourite = try await verdict("2026-09-01")
        XCTAssertEqual(afterFavourite, .favourite)

        // Pressing it again takes the decision back rather than writing the opposite one.
        try await verdictBook.toggleFavourite("2026-09-01")
        let afterUndo = try await verdict("2026-09-01")
        XCTAssertNil(afterUndo, "back to the server's own flag, with nothing to push")

        // A server favourite becomes a deliberate un-favourite.
        try await verdictBook.toggleFavourite("2026-09-00")
        let afterRemoval = try await verdict("2026-09-00")
        XCTAssertEqual(afterRemoval, .notFavourite)

        let asset = try await repository.asset(id: "2026-09-00")
        XCTAssertTrue(asset?.serverFavorite ?? false, "only a push ever changes the server's flag")
        XCTAssertNotNil(asset?.reviewedAt, "deciding about a photo is reviewing it")
    }

    func testAFavouriteRemovedInTheGridReachesTheServerAsOneUnFavourite() async throws {
        try await sync()

        try await verdictBook.toggleFavourite("2026-09-00")
        try await verdictBook.toggleFavourite("2026-09-01")

        let pending = try await repository.pendingVerdictCount()
        XCTAssertEqual(pending, 2)

        let report = await PushEngine(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).push(months: [thisMonth])

        XCTAssertEqual(report.outcome, .pushed)
        XCTAssertEqual(report.favourited, 1)
        XCTAssertEqual(report.unfavourited, 1)

        let calls = server.favoriteCalls
        XCTAssertEqual(calls.count, 2, "one call for true, one for false — never mixed")
        let removal = try XCTUnwrap(calls.first { !$0.isFavorite })
        XCTAssertEqual(removal.ids, ["2026-09-00"], "only the id the user actually judged")
        let addition = try XCTUnwrap(calls.first(where: \.isFavorite))
        XCTAssertEqual(addition.ids, ["2026-09-01"])

        let nothingLeft = try await repository.pendingVerdictCount()
        XCTAssertEqual(nothingLeft, 0)
    }

    func testTakingADecisionBackInTheGridLeavesNothingToPush() async throws {
        try await sync()

        try await verdictBook.toggleFavourite("2026-09-01")
        try await verdictBook.toggleFavourite("2026-09-01")

        let report = await PushEngine(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).push(months: [thisMonth])

        XCTAssertEqual(report.outcome, .nothingToDo)
        XCTAssertTrue(server.favoriteCalls.isEmpty, "an undone heart never reaches the server")
    }

    @MainActor
    func testLocalGridMultiSelectBulkFavouriteDeletionAndShare() async throws {
        let localAssets: [LocalAssetMetadata] = (0..<4).map { idx in
            let date = thisMonth.startUTC.addingTimeInterval(Double(idx) * 3600 + 3600)
            return LocalAssetMetadata(
                id: "local-\(idx)",
                month: thisMonth,
                creationDate: date,
                localDateTime: date,
                width: 1200,
                height: 900,
                isFavorite: idx == 0,
                fileBytes: 500_000,
                isScreenshot: false
            )
        }
        let fakeLocal = FakeLocalPhotoLibrary(status: .authorized, assets: localAssets)
        let settings = SettingsStore(
            defaults: UserDefaults(suiteName: "GridMultiSelectLocal-\(UUID().uuidString)")!,
            keychain: Keychain(service: "com.dacbreakpoint.fastculli.test.\(UUID().uuidString)")
        )
        let env = AppEnvironment(
            settings: settings,
            database: database,
            fileStore: fileStore,
            space: space,
            dateSource: dateSource,
            session: server.makeSession(),
            network: TestNetworkStatus(.wifi),
            localLibrary: fakeLocal
        )

        let grid = GridViewModel(environment: env, month: thisMonth, source: .local)
        await grid.reload()
        XCTAssertEqual(grid.order.count, 4)

        // Select all -> bulk heart must heart the 3 non-hearted photos without un-hearting local-0.
        grid.enterSelectionMode()
        grid.toggleSelectAllVisible()
        XCTAssertTrue(grid.isSelecting)
        XCTAssertTrue(grid.allVisibleSelected)
        XCTAssertFalse(grid.allSelectedAreFavourites)
        XCTAssertEqual(grid.selectedCount, 4)

        await grid.bulkSetFavourite(true)
        XCTAssertFalse(grid.isSelecting, "bulk action exits selection mode")
        XCTAssertTrue(grid.order.allSatisfy(\.isFavourite), "all 4 photos should now be favourites")

        // Bulk un-hearting a locally pending heart clears it cleanly in the Grid state.
        grid.enterSelectionMode(selecting: "local-3")
        XCTAssertTrue(grid.allSelectedAreFavourites)
        await grid.bulkSetFavourite(false)
        XCTAssertFalse(grid.order.first { $0.id == "local-3" }?.isFavourite ?? true)

        // Select 2 photos -> bulk stage for deletion (never deletes immediately from PHPhotoLibrary).
        grid.enterSelectionMode(selecting: "local-1")
        grid.toggleSelection("local-2")
        XCTAssertEqual(grid.selectedCount, 2)
        await grid.bulkSetFlaggedForDeletion(true)

        let flagged = grid.order.filter(\.flaggedForDeletion).map(\.id).sorted()
        XCTAssertEqual(flagged, ["local-1", "local-2"])
        XCTAssertTrue(fakeLocal.deleteBatches.isEmpty, "Hard Rule #3: grid bulk delete only stages for Delete Review")

        // Multi-photo share loads crisp UIImages in chronological order.
        grid.enterSelectionMode(selecting: "local-3")
        grid.toggleSelection("local-0")
        let shared = await grid.loadShareImages(for: grid.selectedPhotos)
        XCTAssertEqual(shared.count, 2)
    }

    @MainActor
    func testImmichGridMultiSelectBulkFavouriteAndNoDeletion() async throws {
        try await sync()
        let settings = SettingsStore(
            defaults: UserDefaults(suiteName: "GridMultiSelectImmich-\(UUID().uuidString)")!,
            keychain: Keychain(service: "com.dacbreakpoint.fastculli.test.\(UUID().uuidString)")
        )
        let env = AppEnvironment(
            settings: settings,
            database: database,
            fileStore: fileStore,
            space: space,
            dateSource: dateSource,
            session: server.makeSession(),
            baseURLOverride: server.baseURL,
            apiKeyOverride: server.apiKey,
            network: TestNetworkStatus(.wifi)
        )

        let grid = GridViewModel(environment: env, month: thisMonth, source: .immich)
        await grid.reload()
        XCTAssertEqual(grid.order.count, 6)

        // Select 2026-09-00 (already server fav) + 2026-09-01 (not fav) and bulk heart.
        grid.enterSelectionMode(selecting: "2026-09-00")
        grid.toggleSelection("2026-09-01")
        await grid.bulkSetFavourite(true)

        let v0 = try await verdict("2026-09-00")
        let v1 = try await verdict("2026-09-01")
        XCTAssertNil(v0, "already-hearted server photo must stay untouched")
        XCTAssertEqual(v1, .favourite)

        // Bulk delete in Immich mode is strictly a no-op.
        grid.enterSelectionMode(selecting: "2026-09-01")
        await grid.bulkSetFlaggedForDeletion(true)
        XCTAssertFalse(grid.order.contains(where: \.flaggedForDeletion))

        // Multi-photo share uses cached previews only (no /original endpoint).
        grid.enterSelectionMode(selecting: "2026-09-00")
        grid.toggleSelection("2026-09-01")
        let shared = await grid.loadShareImages(for: grid.selectedPhotos)
        XCTAssertEqual(shared.count, 2)
    }
}
