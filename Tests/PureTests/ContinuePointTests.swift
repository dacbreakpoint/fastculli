import XCTest
@testable import FastCulli

/// Which photo Continue opens. The month remembers the photo, so deleting photos you already
/// passed cannot move you past ones you never saw.
final class ContinuePointTests: XCTestCase {

    private func photo(_ number: Int, reviewed: Bool) -> PhotoRow {
        PhotoRow(
            id: "p\(number)",
            scopeMonth: "2026-11",
            fileCreatedAt: Date(timeIntervalSince1970: 1_780_000_000 + Double(number)),
            localDateTime: Date(timeIntervalSince1970: 1_780_000_000 + Double(number)),
            width: 4_000,
            height: 3_000,
            serverFavorite: false,
            favoriteAtSync: false,
            reviewedAt: reviewed ? Date(timeIntervalSince1970: 1_780_000_100) : nil,
            missingSince: nil,
            copyState: .local,
            verdictValue: nil,
            verdictPush: nil
        )
    }

    /// 100 photos, 1…49 looked at, stopped on photo 50.
    private var month: [PhotoRow] { (1...100).map { photo($0, reviewed: $0 < 50) } }

    func testDeletingPhotosYouPassedDoesNotSkipTheOnesYouHaveNotSeen() {
        let saved = SavedCursor(photoId: "p50", index: 49)
        let deleted = Set([5, 9, 14, 18, 22, 27, 31, 36, 40, 44].map { "p\($0)" })
        let after = month.filter { !deleted.contains($0.id) }

        XCTAssertEqual(after.count, 90)
        let index = ContinuePoint.index(in: after, saved: saved)
        XCTAssertEqual(after[index].id, "p50", "still the photo you stopped on, not what used to be photo 60")
        XCTAssertEqual(index, 39, "which is now the 40th photo")
    }

    func testTheOldPositionAloneWouldHaveSkippedTen() {
        let deleted = Set([5, 9, 14, 18, 22, 27, 31, 36, 40, 44].map { "p\($0)" })
        let after = month.filter { !deleted.contains($0.id) }
        XCTAssertEqual(after[49].id, "p60", "the bug this replaces: position 50 after the deletion")
    }

    func testAPhotoAlreadyLookedAtMovesOnToTheNextOneLeft() {
        let saved = SavedCursor(photoId: "p20", index: 19)
        XCTAssertEqual(ContinuePoint.photoId(in: month, saved: saved), "p50")
    }

    func testARememberedPhotoThatWasDeletedFallsBackToTheFirstOneLeft() {
        var photos = month
        photos.removeAll { $0.id == "p50" }
        XCTAssertEqual(ContinuePoint.photoId(in: photos, saved: SavedCursor(photoId: "p50", index: 49)), "p51")
    }

    func testPhotosLeftEarlierInTheMonthAreFoundWhenNothingIsLeftAfter() {
        var photos = (1...10).map { photo($0, reviewed: true) }
        photos[2] = photo(3, reviewed: false)
        XCTAssertEqual(ContinuePoint.photoId(in: photos, saved: SavedCursor(photoId: "p8", index: 7)), "p3")
    }

    func testAFinishedMonthStaysOnTheRememberedPhoto() {
        let photos = (1...10).map { photo($0, reviewed: true) }
        XCTAssertEqual(ContinuePoint.photoId(in: photos, saved: SavedCursor(photoId: "p8", index: 7)), "p8")
    }

    func testNothingRememberedStartsAtTheFirstPhotoLeft() {
        XCTAssertEqual(ContinuePoint.photoId(in: month, saved: .none), "p50")
        XCTAssertEqual(ContinuePoint.index(in: [], saved: .none), 0)
    }

    func testRowsSavedBeforeThePhotoWasRememberedUseTheirPosition() {
        XCTAssertEqual(ContinuePoint.photoId(in: month, saved: SavedCursor(photoId: nil, index: 59)), "p60")
        XCTAssertEqual(
            ContinuePoint.photoId(in: month, saved: SavedCursor(photoId: nil, index: 500)), "p100",
            "a position past the end is the last photo"
        )
    }
}

/// Long-press a thumbnail and slide: the range between the first photo and the finger.
final class DragSelectionTests: XCTestCase {
    private let order = (1...10).map { "p\($0)" }

    func testSlidingSelectsEverythingBetween() {
        let drag = DragSelection(anchorId: "p3", order: order, selected: [])
        XCTAssertEqual(drag.selection(over: "p6", order: order), ["p3", "p4", "p5", "p6"])
        XCTAssertEqual(drag.selection(over: "p1", order: order), ["p1", "p2", "p3"], "backwards too")
    }

    func testSlidingBackShrinksTheRangeAndKeepsWhatWasSelectedBefore() {
        let drag = DragSelection(anchorId: "p3", order: order, selected: ["p9"])
        XCTAssertEqual(drag.selection(over: "p6", order: order), ["p3", "p4", "p5", "p6", "p9"])
        XCTAssertEqual(drag.selection(over: "p4", order: order), ["p3", "p4", "p9"])
    }

    func testStartingOnASelectedPhotoTakesPhotosOut() {
        let drag = DragSelection(anchorId: "p3", order: order, selected: ["p2", "p3", "p4", "p5"])
        XCTAssertFalse(drag.adding)
        XCTAssertEqual(drag.selection(over: "p4", order: order), ["p2", "p5"])
    }

    func testAFingerOffTheGridKeepsTheAnchor() {
        let drag = DragSelection(anchorId: "p3", order: order, selected: [])
        XCTAssertEqual(drag.selection(over: nil, order: order), ["p3"])
    }

    /// The review: a hold that lands on a photo the grid no longer shows must not anchor at the
    /// first photo and select a run of photos nobody saw.
    func testAnAnchorTheGridNoLongerShowsSelectsNothing() {
        let drag = DragSelection(anchorId: "gone", order: order, selected: ["p9"])
        XCTAssertEqual(drag.selection(over: "p5", order: order), ["p9"])
    }

    func testAFrameLeftBehindByAPhotoThatWentIsNeverHit() {
        let frames: [String: CGRect] = [
            "gone": CGRect(x: 0, y: 0, width: 100, height: 100),
            "p1": CGRect(x: 0, y: 0, width: 100, height: 100),
            "p2": CGRect(x: 100, y: 0, width: 100, height: 100),
        ]
        for _ in 0..<20 {
            XCTAssertEqual(PhotoHit.id(at: CGPoint(x: 50, y: 50), frames: frames, order: order), "p1")
        }
        XCTAssertNil(PhotoHit.id(at: CGPoint(x: 50, y: 500), frames: frames, order: order))
    }
}
