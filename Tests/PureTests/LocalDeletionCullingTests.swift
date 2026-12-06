import CoreGraphics
import XCTest
@testable import FastCulli

/// Pure tests for Local-mode deletion flagging, mutual exclusivity with favourites, undo,
/// input-method gating, and Grid/Overview filtering.
final class LocalDeletionCullingTests: XCTestCase {

    private func sampleState() -> CullState {
        CullState(photos: [
            CullPhoto(id: "p0", serverFavourite: false),
            CullPhoto(id: "p1", serverFavourite: true),
            CullPhoto(id: "p2", serverFavourite: false),
        ])
    }

    func testFlagForDeletionAndNextMarksReviewedFlagsAndAdvances() {
        var state = sampleState()
        let effects = CullReducer.reduce(&state, .flagForDeletionAndNext)

        XCTAssertEqual(state.cursor, 1)
        XCTAssertTrue(state.photos[0].flaggedForDeletion)
        XCTAssertEqual(state.deletionCount, 1)
        XCTAssertTrue(effects.contains(.markReviewed(id: "p0")))
        XCTAssertTrue(effects.contains(.setFlaggedForDeletion(id: "p0", flagged: true)))
        XCTAssertTrue(effects.contains(.confirm(.flaggedForDeletion)))
    }

    func testToggleFlagForDeletionWorksInPlaceWithoutAdvancing() {
        var state = sampleState()
        let first = CullReducer.reduce(&state, .toggleFlagForDeletion)
        XCTAssertEqual(state.cursor, 0)
        XCTAssertTrue(state.photos[0].flaggedForDeletion)
        XCTAssertTrue(first.contains(.setFlaggedForDeletion(id: "p0", flagged: true)))

        let second = CullReducer.reduce(&state, .toggleFlagForDeletion)
        XCTAssertEqual(state.cursor, 0)
        XCTAssertFalse(state.photos[0].flaggedForDeletion)
        XCTAssertTrue(second.contains(.setFlaggedForDeletion(id: "p0", flagged: false)))
        XCTAssertTrue(second.contains(.confirm(.unflaggedForDeletion)))
    }

    func testFavouriteAndDeletionAreMutuallyExclusive() {
        var state = sampleState()

        // Heart photo 0, then flag it for deletion: pending favourite clears.
        _ = CullReducer.reduce(&state, .toggleFavourite)
        XCTAssertTrue(state.photos[0].isFavourite)
        XCTAssertEqual(state.photos[0].verdict, .favourite)

        let flagEffects = CullReducer.reduce(&state, .toggleFlagForDeletion)
        XCTAssertTrue(state.photos[0].flaggedForDeletion)
        XCTAssertNil(state.photos[0].verdict)
        XCTAssertFalse(state.photos[0].isFavourite)
        XCTAssertTrue(flagEffects.contains(.clearVerdict(id: "p0")))
        XCTAssertTrue(flagEffects.contains(.setFlaggedForDeletion(id: "p0", flagged: true)))

        // Hearting it again clears the deletion flag and restores favourite.
        let heartEffects = CullReducer.reduce(&state, .toggleFavourite)
        XCTAssertFalse(state.photos[0].flaggedForDeletion)
        XCTAssertTrue(state.photos[0].isFavourite)
        XCTAssertEqual(state.photos[0].verdict, .favourite)
        XCTAssertTrue(heartEffects.contains(.setFlaggedForDeletion(id: "p0", flagged: false)))
        XCTAssertTrue(heartEffects.contains(.setVerdict(id: "p0", value: .favourite)))
    }

    func testFlaggingAnOriginFavouriteHidesFavouriteUntilUnflagged() {
        var state = sampleState()
        _ = CullReducer.reduce(&state, .next) // cursor = 1 (p1 has serverFavourite = true)
        XCTAssertTrue(state.photos[1].isFavourite)

        _ = CullReducer.reduce(&state, .toggleFlagForDeletion)
        XCTAssertTrue(state.photos[1].flaggedForDeletion)
        XCTAssertFalse(state.photos[1].isFavourite)

        // Hearting it again unflags it and restores the original favourite without writing a redundant verdict.
        let effects = CullReducer.reduce(&state, .toggleFavourite)
        XCTAssertFalse(state.photos[1].flaggedForDeletion)
        XCTAssertTrue(state.photos[1].isFavourite)
        XCTAssertNil(state.photos[1].verdict)
        XCTAssertTrue(effects.contains(.setFlaggedForDeletion(id: "p1", flagged: false)))
    }

    func testUndoRestoresDeletionFlagAndPreviousVerdict() {
        var state = sampleState()
        _ = CullReducer.reduce(&state, .toggleFavourite) // p0 is now hearted
        _ = CullReducer.reduce(&state, .flagForDeletionAndNext) // p0 flagged, verdict cleared, cursor = 1
        XCTAssertEqual(state.cursor, 1)
        XCTAssertTrue(state.photos[0].flaggedForDeletion)
        XCTAssertNil(state.photos[0].verdict)

        let undoEffects = CullReducer.reduce(&state, .undo)
        XCTAssertEqual(state.cursor, 0)
        XCTAssertFalse(state.photos[0].flaggedForDeletion)
        XCTAssertEqual(state.photos[0].verdict, .favourite)
        XCTAssertTrue(undoEffects.contains(.setFlaggedForDeletion(id: "p0", flagged: false)))
        XCTAssertTrue(undoEffects.contains(.setVerdict(id: "p0", value: .favourite)))
    }

    func testDeletionInputsAreGatedByAllowsDeletion() {
        let immichContext = CullingContext(allowsDeletion: false)
        let localContext = CullingContext(allowsDeletion: true)
        let zoomedLocal = CullingContext(zoomed: true, allowsDeletion: true)

        for method in [ZonesMethod() as any CullingMethod, RailsMethod()] {
            XCTAssertNil(method.action(for: .swipeDown, context: immichContext))
            XCTAssertNil(method.action(for: .key(.d), context: immichContext))
            XCTAssertNil(method.action(for: .key(.delete), context: immichContext))

            XCTAssertEqual(method.action(for: .swipeDown, context: localContext), .flagForDeletionAndNext)
            XCTAssertEqual(method.action(for: .key(.d), context: localContext), .flagForDeletionAndNext)
            XCTAssertEqual(method.action(for: .key(.delete), context: localContext), .flagForDeletionAndNext)
            XCTAssertNil(method.action(for: .swipeDown, context: zoomedLocal))
        }

        XCTAssertNil(RailsMethod().action(for: .rail(.flagForDeletion), context: immichContext))
        XCTAssertEqual(RailsMethod().action(for: .rail(.flagForDeletion), context: localContext), .flagForDeletionAndNext)
    }

    func testOverviewAndGridFilterExposeToDeleteOnlyForLocal() {
        XCTAssertFalse(GridFilter.filters(for: .immich).contains(.toDelete))
        XCTAssertTrue(GridFilter.filters(for: .local).contains(.toDelete))
        XCTAssertFalse(MonthGroup.groups(for: .immich).contains(.toDelete))
        XCTAssertTrue(MonthGroup.groups(for: .local).contains(.toDelete))

        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let flagged = PhotoRow(
            id: "l1",
            scopeMonth: "2026-09",
            fileCreatedAt: now,
            localDateTime: now,
            width: 4000,
            height: 3000,
            serverFavorite: false,
            reviewedAt: now,
            copyState: .local,
            source: .local,
            flaggedForDeletion: true
        )
        let normal = PhotoRow(
            id: "l2",
            scopeMonth: "2026-09",
            fileCreatedAt: now,
            localDateTime: now,
            width: 4000,
            height: 3000,
            serverFavorite: true,
            reviewedAt: now,
            copyState: .local,
            source: .local,
            flaggedForDeletion: false
        )

        let overview = MonthOverview(photos: [flagged, normal])
        XCTAssertEqual(overview.count(in: .toDelete), 1)
        XCTAssertEqual(overview.photos(in: .toDelete).map(\.id), ["l1"])
        XCTAssertEqual(overview.count(in: .hearted), 1)
        XCTAssertTrue(GridFilter.toDelete.matches(flagged))
        XCTAssertFalse(GridFilter.toDelete.matches(normal))
    }
}
