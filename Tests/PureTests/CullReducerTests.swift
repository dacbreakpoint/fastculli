import XCTest
@testable import FastCulli

/// The reducer as a table of (state, action) → state, lifted from the logic prototype.
final class CullReducerTests: XCTestCase {

    /// p0 plain, p1 a server favourite from months ago, p2 plain, p3 plain.
    private func state(cursor: Int = 0) -> CullState {
        CullState(
            photos: [
                CullPhoto(id: "p0", serverFavourite: false),
                CullPhoto(id: "p1", serverFavourite: true),
                CullPhoto(id: "p2", serverFavourite: false),
                CullPhoto(id: "p3", serverFavourite: false),
            ],
            cursor: cursor
        )
    }

    @discardableResult
    private func send(_ state: inout CullState, _ actions: CullingAction...) -> [CullEffect] {
        actions.flatMap { CullReducer.reduce(&state, $0) }
    }

    // MARK: - next

    func testNextAdvancesAndMarksThePhotoReviewed() {
        var state = state()
        let effects = send(&state, .next)

        XCTAssertEqual(state.cursor, 1)
        XCTAssertEqual(state.undo, [.advance])
        XCTAssertEqual(effects, [.markReviewed(id: "p0")])
    }

    func testNextOnTheLastPhotoShowsTheEndCardInsteadOfFallingOff() {
        var state = state(cursor: 3)
        let effects = send(&state, .next)

        XCTAssertEqual(state.cursor, 3, "the cursor stays on the last photo")
        XCTAssertTrue(state.atEnd)
        XCTAssertEqual(effects, [.markReviewed(id: "p3"), .reachedEnd])
    }

    // MARK: - favouriteAndNext

    func testFavouriteAndNextSetsAPendingVerdictConfirmsAndAdvances() {
        var state = state()
        let effects = send(&state, .favouriteAndNext)

        XCTAssertEqual(state.photos[0].verdict, .favourite)
        XCTAssertEqual(state.cursor, 1)
        XCTAssertEqual(state.undo, [.favouriteSet("p0")])
        XCTAssertEqual(effects, [
            .markReviewed(id: "p0"),
            .setVerdict(id: "p0", value: .favourite),
            .confirm(.favourited),
            .haptic(.success),
        ])
    }

    func testFavouriteOnAPhotoThatIsAlreadyAServerFavouriteOnlySaysSo() {
        var state = state(cursor: 1)
        let effects = send(&state, .favouriteAndNext)

        XCTAssertNil(state.photos[1].verdict, "the server value is untouched — nothing to push")
        XCTAssertTrue(state.photos[1].serverFavourite)
        XCTAssertEqual(state.cursor, 2)
        XCTAssertEqual(state.undo, [.advance], "so undo has nothing to clear")
        XCTAssertEqual(effects, [.markReviewed(id: "p1"), .confirm(.alreadyFavourite), .haptic(.success)])
    }

    func testFavouriteOnTheLastPhotoStillShowsTheEndCard() {
        var state = state(cursor: 3)
        send(&state, .favouriteAndNext)

        XCTAssertEqual(state.photos[3].verdict, .favourite)
        XCTAssertTrue(state.atEnd)
        XCTAssertEqual(state.cursor, 3)
    }

    // MARK: - undo

    func testUndoAfterAFavouriteClearsTheVerdictAndStepsBack() {
        var state = state()
        send(&state, .favouriteAndNext)
        let effects = send(&state, .undo)

        XCTAssertNil(state.photos[0].verdict)
        XCTAssertEqual(state.cursor, 0)
        XCTAssertEqual(state.undo, [])
        XCTAssertEqual(effects, [.undoVerdict(id: "p0")])
    }

    /// A photo you had already un-favourited, then hearted after all: undo brings the
    /// un-favourite back rather than dropping both decisions.
    func testUndoAfterHeartingAnUnFavouriteBringsTheUnFavouriteBack() {
        var state = state(cursor: 1)
        send(&state, .toggleFavourite)       // p1 was a server favourite; now notFavourite
        send(&state, .favouriteAndNext)      // changed your mind
        XCTAssertEqual(state.undo, [.favouriteSet("p1", previous: .notFavourite)])

        let effects = send(&state, .undo)

        XCTAssertEqual(state.photos[1].verdict, .notFavourite)
        XCTAssertEqual(effects, [.undoVerdict(id: "p1")])
    }

    func testUndoAfterAPlainNextOnlyMovesTheCursor() {
        var state = state()
        send(&state, .next)
        let effects = send(&state, .undo)

        XCTAssertEqual(state.cursor, 0)
        XCTAssertEqual(effects, [], "nothing to clear")
    }

    /// The walkthrough the whole safety story hangs on.
    func testUndoOntoAnOldServerFavouriteNeverClearsIt() {
        var state = state()
        send(&state, .next)              // cursor on p1, an old server favourite
        send(&state, .favouriteAndNext)  // no-op flash, cursor to p2
        let effects = send(&state, .undo)

        XCTAssertEqual(state.cursor, 1)
        XCTAssertTrue(state.photos[1].serverFavourite, "still a favourite on the server")
        XCTAssertNil(state.photos[1].verdict, "and still carries no verdict")
        XCTAssertFalse(effects.contains {
            switch $0 {
            case .clearVerdict, .undoVerdict: return true
            default: return false
            }
        })
    }

    func testUndoOnTheFirstPhotoWithAnEmptyStackOnlyBumps() {
        var state = state()
        let effects = send(&state, .undo)

        XCTAssertEqual(state.cursor, 0)
        XCTAssertEqual(effects, [.haptic(.bump)], "you cannot fall off the start")
    }

    func testUndoUnwindsSeveralDecisionsInOrder() {
        var state = state()
        send(&state, .favouriteAndNext, .next, .favouriteAndNext)
        XCTAssertEqual(state.cursor, 3)
        XCTAssertEqual(state.undo, [.favouriteSet("p0"), .advance, .favouriteSet("p2")])

        send(&state, .undo)
        XCTAssertNil(state.photos[2].verdict)
        XCTAssertEqual(state.cursor, 2)

        send(&state, .undo)
        XCTAssertEqual(state.cursor, 1)
        XCTAssertEqual(state.photos[0].verdict, .favourite, "that one was not the last action")

        send(&state, .undo)
        XCTAssertNil(state.photos[0].verdict)
        XCTAssertEqual(state.cursor, 0)
        XCTAssertEqual(state.undo, [])
    }

    // MARK: - back

    func testBackStepsBackWithoutChangingAnything() {
        var state = state(cursor: 2)
        state.photos[1].verdict = .favourite
        let effects = send(&state, .back)

        XCTAssertEqual(state.cursor, 1)
        XCTAssertEqual(state.photos[1].verdict, .favourite, "back is a look, not a decision")
        XCTAssertEqual(state.undo, [.advance])
        XCTAssertEqual(effects, [])
    }

    func testBackOnTheFirstPhotoBumps() {
        var state = state()
        let effects = send(&state, .back)

        XCTAssertEqual(state.cursor, 0)
        XCTAssertEqual(effects, [.haptic(.bump)])
    }

    func testUndoAfterBackStepsBackAgainRatherThanRetracingIt() {
        var state = state(cursor: 2)
        send(&state, .back)
        XCTAssertEqual(state.cursor, 1)

        send(&state, .undo)
        XCTAssertEqual(state.cursor, 0, "back pushed an advance, so undo consumes it and steps back")
        XCTAssertEqual(state.undo, [])
    }

    // MARK: - the trail

    /// A heart two photos back is fixed in one tap: the trail takes you to it with its heart
    /// still showing, and nothing on the way is decided or taken back.
    func testATrailDotJumpsBackToThatPhotoWithItsHeartShowing() {
        var state = state()
        send(&state, .toggleFavourite, .next, .next, .next)
        XCTAssertEqual(state.cursor, 3)

        let effects = send(&state, .jumpBack(to: "p0"))

        XCTAssertEqual(state.cursor, 0)
        XCTAssertEqual(state.photos[0].verdict, .favourite, "the jump is a look, not an undo")
        XCTAssertEqual(effects, [], "nothing is written on the way")
        XCTAssertEqual(state.undo.suffix(3), [.advance, .advance, .advance], "three Backs in one")
    }

    func testUndoAfterAJumpKeepsSteppingBack() {
        var state = state(cursor: 3)
        send(&state, .jumpBack(to: "p2"))
        send(&state, .undo)
        XCTAssertEqual(state.cursor, 1, "the jump went on the stack like a Back")
    }

    func testAJumpForwardOrToAPhotoNotInTheSessionOnlyBumps() {
        var state = state(cursor: 1)
        XCTAssertEqual(send(&state, .jumpBack(to: "p3")), [.haptic(.bump)])
        XCTAssertEqual(send(&state, .jumpBack(to: "p1")), [.haptic(.bump)], "the photo on screen")
        XCTAssertEqual(send(&state, .jumpBack(to: "nope")), [.haptic(.bump)])
        XCTAssertEqual(state.cursor, 1)
        XCTAssertEqual(state.undo, [])
    }

    func testAJumpFromTheEndCardGoesBackIntoTheMonth() {
        var state = state(cursor: 3)
        send(&state, .next)
        XCTAssertTrue(state.atEnd)

        send(&state, .jumpBack(to: "p1"))
        XCTAssertFalse(state.atEnd)
        XCTAssertEqual(state.cursor, 1)
    }

    // MARK: - photos that arrive during a Session

    func testPhotosThatArriveGoInTheirPlaceAndTheCursorStaysPut() {
        var state = CullState(
            photos: [CullPhoto(id: "a", serverFavourite: false), CullPhoto(id: "c", serverFavourite: false)],
            cursor: 1
        )
        state.photos[0].verdict = .favourite

        let added = state.absorb([
            CullPhoto(id: "a", serverFavourite: false),
            CullPhoto(id: "b", serverFavourite: true),
            CullPhoto(id: "c", serverFavourite: false),
            CullPhoto(id: "d", serverFavourite: false),
        ])

        XCTAssertEqual(added, 2)
        XCTAssertEqual(state.photos.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(state.current?.id, "c", "still on the photo you were looking at")
        XCTAssertEqual(state.photos[0].verdict, .favourite, "the Session's decision survives")
        XCTAssertTrue(state.photos[1].serverFavourite)
    }

    func testAPhotoThatArrivesBeforeEverythingGoesFirst() {
        var state = CullState(photos: [CullPhoto(id: "b", serverFavourite: false)])
        state.absorb([CullPhoto(id: "a", serverFavourite: false), CullPhoto(id: "b", serverFavourite: false)])
        XCTAssertEqual(state.photos.map(\.id), ["a", "b"])
        XCTAssertEqual(state.current?.id, "b")
    }

    func testNothingNewChangesNothing() {
        var state = state(cursor: 2)
        let before = state
        XCTAssertEqual(state.absorb([CullPhoto(id: "p0", serverFavourite: false)]), 0)
        XCTAssertEqual(state, before)
    }

    /// The wall: at the last photo that has arrived, Next shows the card; once more photos are
    /// in, dismissing it and going on is the Next the thumb already asked for.
    func testAtTheWallNewPhotosLetTheSessionWalkOn() {
        var state = CullState(photos: [CullPhoto(id: "a", serverFavourite: false)])
        send(&state, .next)
        XCTAssertTrue(state.atEnd)

        state.absorb([CullPhoto(id: "a", serverFavourite: false), CullPhoto(id: "b", serverFavourite: false)])
        send(&state, .dismissEndCard, .next)

        XCTAssertFalse(state.atEnd)
        XCTAssertEqual(state.current?.id, "b")
    }

    // MARK: - the heart button

    func testTheHeartButtonUnFavouritesAServerFavouriteAsAPendingVerdict() {
        var state = state(cursor: 1)
        let effects = send(&state, .toggleFavourite)

        XCTAssertEqual(state.photos[1].verdict, .notFavourite)
        XCTAssertFalse(state.photos[1].isFavourite)
        XCTAssertTrue(state.photos[1].serverFavourite, "the server flag is only changed by a push")
        XCTAssertEqual(effects, [
            .setVerdict(id: "p1", value: .notFavourite),
            .markReviewed(id: "p1"),
            .confirm(.unfavourited),
            .haptic(.warning),
        ])
        XCTAssertEqual(state.cursor, 1, "it does not advance: this is deliberate")
    }

    func testTheHeartButtonOnAPlainPhotoFavouritesItWithoutAdvancing() {
        var state = state()
        let effects = send(&state, .toggleFavourite)

        XCTAssertEqual(state.photos[0].verdict, .favourite)
        XCTAssertEqual(state.cursor, 0)
        XCTAssertEqual(effects, [
            .setVerdict(id: "p0", value: .favourite),
            .markReviewed(id: "p0"),
            .confirm(.favourited),
            .haptic(.success),
        ])
    }

    /// The accidental heart: press it again and the decision is gone, not replaced by an
    /// un-favourite that would then be pushed to a server that never had it.
    func testTheHeartButtonTakesYourOwnFavouriteBackRatherThanStackingAnUnFavourite() {
        var state = state()
        send(&state, .toggleFavourite)
        let effects = send(&state, .toggleFavourite)

        XCTAssertNil(state.photos[0].verdict, "back to the server's own flag")
        XCTAssertFalse(state.photos[0].isFavourite)
        XCTAssertEqual(effects, [.clearVerdict(id: "p0"), .confirm(.restored), .haptic(.success)])
    }

    func testTheHeartButtonTakesYourOwnUnFavouriteBackToo() {
        var state = state(cursor: 1)
        send(&state, .toggleFavourite)
        XCTAssertEqual(state.photos[1].verdict, .notFavourite)

        send(&state, .toggleFavourite)
        XCTAssertNil(state.photos[1].verdict)
        XCTAssertTrue(state.photos[1].isFavourite, "it is a server favourite again")
    }

    /// Clearing a favourite the Session set must not leave a stack entry that would clear it a
    /// second time, but the advance it stood for still has to step back.
    func testClearingAFavouriteFromTheHeartButtonLeavesUndoStillAbleToStepBack() {
        var state = state()
        send(&state, .favouriteAndNext)      // p0 favourited, now on p1
        send(&state, .back)                  // back on p0, undo == [.favouriteSet(p0), .advance]
        send(&state, .toggleFavourite)       // take it back by hand

        XCTAssertNil(state.photos[0].verdict)
        XCTAssertEqual(state.undo, [.advance, .advance], "the entry no longer clears anything")

        send(&state, .undo)
        XCTAssertEqual(state.cursor, 0)
        XCTAssertNil(state.photos[0].verdict, "and there is nothing left to clear twice")
    }

    func testAnUnFavouriteIsNotOnTheUndoStack() {
        var state = state(cursor: 1)
        send(&state, .toggleFavourite)
        XCTAssertEqual(state.undo, [], "the button is its own undo")

        send(&state, .undo)
        XCTAssertEqual(state.photos[1].verdict, .notFavourite, "a deliberate decision survives a bump")
    }

    // MARK: - end card and zoom

    func testDismissingTheEndCardPutsYouBackOnTheLastPhoto() {
        var state = state(cursor: 3)
        send(&state, .next)
        XCTAssertTrue(state.atEnd)

        send(&state, .dismissEndCard)
        XCTAssertFalse(state.atEnd)
        XCTAssertEqual(state.cursor, 3)
    }

    func testUndoFromTheEndCardGoesBackIntoTheMonth() {
        var state = state(cursor: 3)
        send(&state, .favouriteAndNext)
        XCTAssertTrue(state.atEnd)

        send(&state, .undo)
        XCTAssertFalse(state.atEnd)
        XCTAssertNil(state.photos[3].verdict)
    }

    func testZoomIsJustAFlag() {
        var state = state()
        send(&state, .setZoom(true))
        XCTAssertTrue(state.zoomed)
        send(&state, .setZoom(false))
        XCTAssertFalse(state.zoomed)
    }

    // MARK: - derived

    func testFavouriteCountSeesBothServerFlagsAndVerdicts() {
        var state = state()
        XCTAssertEqual(state.favouriteCount, 1)

        send(&state, .favouriteAndNext)
        XCTAssertEqual(state.favouriteCount, 2)

        send(&state, .toggleFavourite)
        XCTAssertEqual(state.favouriteCount, 1, "p1 now carries a notFavourite verdict")
    }

    func testTheVerdictTrailIsTheLastSixPhotosYouPassedNewestFirst() {
        var state = CullState(photos: (0..<10).map { CullPhoto(id: "p\($0)", serverFavourite: $0 == 1) })
        send(&state, .favouriteAndNext)  // p0 favourited
        for _ in 0..<7 { send(&state, .next) }

        XCTAssertEqual(state.trail().map(\.id), ["p7", "p6", "p5", "p4", "p3", "p2"])
        XCTAssertEqual(state.trail(limit: 3).map(\.id), ["p7", "p6", "p5"])

        // From near the start the trail is just what there is, and carries each photo's state.
        var fresh = CullState(photos: (0..<10).map { CullPhoto(id: "p\($0)", serverFavourite: $0 == 1) })
        XCTAssertEqual(fresh.trail(), [], "nothing passed yet")
        send(&fresh, .favouriteAndNext)
        send(&fresh, .next)
        XCTAssertEqual(fresh.trail().map(\.id), ["p1", "p0"])
        XCTAssertEqual(fresh.trail()[0].verdict, nil, "p1 is an old server favourite")
        XCTAssertTrue(fresh.trail()[0].isFavourite)
        XCTAssertEqual(fresh.trail()[1].verdict, .favourite, "p0 is a fresh, pending one")
    }

    func testAnEmptySessionIsInert() {
        var state = CullState(photos: [])
        for action in [CullingAction.next, .favouriteAndNext, .undo, .back, .toggleFavourite, .jumpBack(to: "p0")] {
            XCTAssertEqual(CullReducer.reduce(&state, action), [], "\(action)")
        }
        XCTAssertEqual(state.cursor, 0)
    }
}
