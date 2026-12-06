import GRDB
import XCTest
@testable import FastCulli

/// End-to-end engine tests for `LocalLibraryStore` using a real GRDB temp database and
/// `FakeLocalPhotoLibrary`.
final class LocalLibraryStoreTests: XCTestCase {

    private var database: AppDatabase!
    private var library: FakeLocalPhotoLibrary!
    private var store: LocalLibraryStore!
    private let fixedDate = Date(timeIntervalSince1970: 1_790_000_000) // September 2026

    override func setUp() async throws {
        try await super.setUp()
        database = try AppDatabase.inMemory()
        library = FakeLocalPhotoLibrary(
            status: .authorized,
            assets: FakeLocalPhotoLibrary.uiTestAssets(now: fixedDate)
        )
        store = LocalLibraryStore(
            database: database,
            library: library,
            dateSource: .fixed(fixedDate)
        )
    }

    func testSnapshotBucketsMonthsAndComputesTotals() async throws {
        let snap = try await store.snapshot()
        XCTAssertEqual(snap.authorization, .authorized)
        XCTAssertEqual(snap.months.count, 3)
        XCTAssertEqual(snap.totalPhotos, 20)
        XCTAssertEqual(snap.totalHearts, 5) // 2 + 1 + 2 in uiTestAssets
        XCTAssertEqual(snap.pendingFavoriteCount, 0)
        XCTAssertTrue(snap.flaggedForDeletion.isEmpty)
    }

    func testPendingFavoritesBatchIntoOnePhotoKitCall() async throws {
        // local-cur-00 is not favourite; local-cur-02 is already favourite in Photos.
        _ = try await store.recordDecision(.favourite, for: "local-cur-00")
        _ = try await store.recordDecision(.notFavourite, for: "local-cur-02")

        let before = try await store.snapshot()
        XCTAssertEqual(before.pendingFavoriteCount, 2)
        XCTAssertEqual(library.favoriteBatches.count, 0, "nothing hits PhotoKit until Apply")

        let applied = try await store.applyPendingFavorites()
        XCTAssertEqual(applied, 2)
        XCTAssertEqual(library.favoriteBatches.count, 1, "one batched performChanges transaction")
        XCTAssertEqual(library.favoriteBatches[0].setTrue, ["local-cur-00"])
        XCTAssertEqual(library.favoriteBatches[0].setFalse, ["local-cur-02"])

        let after = try await store.snapshot()
        XCTAssertEqual(after.pendingFavoriteCount, 0)
        let curMonth = MonthKey(localOf: fixedDate, calendar: .current)
        let rows = await store.photos(in: curMonth)
        XCTAssertTrue(rows.first { $0.id == "local-cur-00" }?.isFavourite == true)
        XCTAssertTrue(rows.first { $0.id == "local-cur-02" }?.isFavourite == false)
    }

    /// A selection handed to delete can only ever delete photos that are marked.
    func testDeletingASelectionSkipsPhotosThatAreNotMarked() async throws {
        try await store.setFlaggedForDeletion(true, for: "local-cur-00")
        let deleted = try await store.deleteFlaggedAssets(ids: ["local-cur-00", "local-cur-01"])
        XCTAssertEqual(deleted, 1)
        XCTAssertEqual(library.deleteBatches, [["local-cur-00"]])
        XCTAssertTrue(library.currentAssets.contains { $0.id == "local-cur-01" })
    }

    func testDeletionStagingPreviewUnflagAndBatchedDelete() async throws {
        // Flag three photos across two months.
        try await store.setFlaggedForDeletion(true, for: "local-cur-00")
        try await store.setFlaggedForDeletion(true, for: "local-cur-01")
        try await store.setFlaggedForDeletion(true, for: "local-prev-00")

        var snap = try await store.snapshot()
        XCTAssertEqual(snap.flaggedForDeletion.count, 3)
        XCTAssertGreaterThan(snap.flaggedForDeletionBytes, 0)
        XCTAssertEqual(library.deleteBatches.count, 0, "staging never deletes immediately")

        // Rescue one keeper from the preview list.
        try await store.setFlaggedForDeletion(false, for: "local-cur-01")
        snap = try await store.snapshot()
        XCTAssertEqual(snap.flaggedForDeletion.count, 2)

        // Confirm "Delete all" -> one single batched PhotoKit deleteAssets call.
        let deleted = try await store.deleteFlaggedAssets()
        XCTAssertEqual(deleted, 2)
        XCTAssertEqual(library.deleteBatches.count, 1)
        XCTAssertEqual(library.deleteBatches[0], ["local-cur-00", "local-prev-00"])

        let after = try await store.snapshot()
        XCTAssertEqual(after.totalPhotos, 18)
        XCTAssertTrue(after.flaggedForDeletion.isEmpty)
        XCTAssertEqual(after.flaggedForDeletionBytes, 0)
        // local-cur-01 survived!
        XCTAssertTrue(library.currentAssets.contains { $0.id == "local-cur-01" })
    }

    /// The user's report: stopped part way into a month, deleted photos already passed, and
    /// Continue opened a photo further on than where they stopped.
    func testContinueAfterDeletingPassedPhotosOpensThePhotoYouStoppedOn() async throws {
        let month = MonthKey(utcOf: fixedDate)
        let photos = await store.photos(in: month)
        XCTAssertGreaterThanOrEqual(photos.count, 4)
        let stoppedOn = photos[3]

        // Looked at the first three, marked two of them, stopped on the fourth.
        for photo in photos.prefix(3) {
            _ = try await store.recordDecision(.pass, for: photo.id)
        }
        try await store.setFlaggedForDeletion(true, for: photos[0].id)
        try await store.setFlaggedForDeletion(true, for: photos[1].id)
        await store.saveCursor(SavedCursor(photoId: stoppedOn.id, index: 3), for: month)

        _ = try await store.deleteFlaggedAssets()

        let after = await store.photos(in: month)
        let saved = await store.savedCursor(for: month)
        XCTAssertEqual(saved.photoId, stoppedOn.id)
        XCTAssertEqual(ContinuePoint.photoId(in: after, saved: saved), stoppedOn.id)
        XCTAssertNotEqual(after[min(3, after.count - 1)].id, stoppedOn.id, "the old position would have skipped ahead")
    }

    func testFlaggingForDeletionAndFavouritingAreMutuallyExclusiveInStore() async throws {
        _ = try await store.recordDecision(.favourite, for: "local-cur-00")
        var snap = try await store.snapshot()
        XCTAssertEqual(snap.pendingFavoriteCount, 1)

        // Flagging clears pending favourite.
        try await store.setFlaggedForDeletion(true, for: "local-cur-00")
        snap = try await store.snapshot()
        XCTAssertEqual(snap.pendingFavoriteCount, 0)
        XCTAssertEqual(snap.flaggedForDeletion.map(\.id), ["local-cur-00"])

        // Toggling favourite clears deletion flag.
        let verdict = try await store.toggleFavourite(for: "local-cur-00")
        XCTAssertEqual(verdict, .favourite)
        snap = try await store.snapshot()
        XCTAssertEqual(snap.pendingFavoriteCount, 1)
        XCTAssertTrue(snap.flaggedForDeletion.isEmpty)
    }

    func testMarkDoneAndReopenRestoresOnlyStampedMarks() async throws {
        let month = MonthKey(localOf: fixedDate, calendar: .current)
        _ = try await store.recordDecision(.favourite, for: "local-cur-00")

        try await store.markDone(month)
        var snap = try await store.snapshot()
        let summary = try XCTUnwrap(snap.months.first { $0.month == month })
        XCTAssertEqual(summary.reviewedCount, 10)
        XCTAssertTrue(summary.isFullyLookedAt)

        try await store.reopen(month)
        snap = try await store.snapshot()
        let reopened = try XCTUnwrap(snap.months.first { $0.month == month })
        XCTAssertEqual(reopened.reviewedCount, 1, "only the hearted photo keeps its reviewed mark")
    }

    func testScreenshotsPileFiltersScreenshotsAndReflectsDecisions() async throws {
        let snap = try await store.snapshot()
        XCTAssertEqual(snap.screenshotCount, 3)

        let shots = await store.screenshots()
        XCTAssertEqual(shots.count, 3)
        XCTAssertEqual(shots.map(\.id), ["local-cur-09", "local-cur-08", "local-prev-05"])

        try await store.setFlaggedForDeletion(true, for: "local-cur-09")
        let updated = await store.screenshots()
        XCTAssertEqual(updated.first { $0.id == "local-cur-09" }?.flaggedForDeletion, true)
    }

    func testOptionalImmichReviewedSyncMarksMatchingLocalPhotosReversibly() async throws {
        let curMonth = MonthKey(localOf: fixedDate, calendar: .current)
        let localRows = await store.photos(in: curMonth)
        let first = try XCTUnwrap(localRows.first)
        let second = try XCTUnwrap(localRows.dropFirst().first)

        let fixed = fixedDate
        // Seed two reviewed Immich assets: one matched by deviceAssetId, one by timestamp + swapped dimensions.
        try await database.writer.write { db in
            try Scope(month: curMonth, createdAt: fixed).insert(db)
            try Asset(
                id: "im-reviewed-exact",
                scopeMonth: curMonth.string,
                fileCreatedAt: fixed.addingTimeInterval(-9999),
                localDateTime: fixed.addingTimeInterval(-9999),
                width: 100,
                height: 100,
                thumbhash: nil,
                checksum: nil,
                serverFavorite: false,
                favoriteAtSync: nil,
                updatedAt: fixed,
                missingSince: nil,
                reviewedAt: fixed,
                deviceAssetId: first.id
            ).insert(db)

            try Asset(
                id: "im-reviewed-meta",
                scopeMonth: curMonth.string,
                fileCreatedAt: second.fileCreatedAt.addingTimeInterval(1.0),
                localDateTime: second.localDateTime,
                width: second.height,
                height: second.width,
                thumbhash: nil,
                checksum: nil,
                serverFavorite: false,
                favoriteAtSync: nil,
                updatedAt: fixed,
                missingSince: nil,
                reviewedAt: fixed,
                deviceAssetId: nil
            ).insert(db)
        }

        // Default (off): neither photo is marked reviewed in Local.
        let snapOff = try await store.snapshot()
        XCTAssertEqual(snapOff.months.first { $0.month == curMonth }?.reviewedCount, 0)

        // Enabled: both matched photos count as reviewed immediately, offline.
        let storeOn = LocalLibraryStore(
            database: database,
            library: library,
            dateSource: .fixed(fixedDate),
            includeImmichReviewed: { true }
        )
        let snapOn = try await storeOn.snapshot()
        XCTAssertEqual(snapOn.months.first { $0.month == curMonth }?.reviewedCount, 2)
        let mergedRows = await storeOn.photos(in: curMonth)
        XCTAssertTrue(mergedRows.first { $0.id == first.id }?.isReviewed == true)
        XCTAssertTrue(mergedRows.first { $0.id == second.id }?.isReviewed == true)

        // Turning it off again is 100% reversible (localPhotoState was never mutated).
        let snapOffAgain = try await store.snapshot()
        XCTAssertEqual(snapOffAgain.months.first { $0.month == curMonth }?.reviewedCount, 0)

        // Marking a past Immich month "Mark as done" (scope.markedDoneAt) also marks that whole
        // month's local photos as looked at when enabled.
        let prevMonth = curMonth.advanced(byMonths: -1)
        try await database.writer.write { db in
            var prevScope = Scope(month: prevMonth, createdAt: fixed)
            prevScope.markedDoneAt = fixed
            try prevScope.insert(db)
        }
        let snapDoneMonth = try await storeOn.snapshot()
        let prevSummary = try XCTUnwrap(snapDoneMonth.months.first { $0.month == prevMonth })
        XCTAssertTrue(prevSummary.isFullyLookedAt, "past Immich month marked done carries over to Local when toggle is on")
    }
}
