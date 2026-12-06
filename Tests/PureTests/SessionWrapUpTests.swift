import XCTest
@testable import FastCulli

/// The sentences of the end card and the catch-up card, and the month the end card offers next.
final class SessionWrapUpTests: XCTestCase {

    // MARK: - The pace

    func testAMonthCulledInOneSittingSaysHowFastItWent() {
        XCTAssertEqual(
            CullPace.sentence(reviewed: 288, total: 288, lookedAtNow: 288, elapsed: 22 * 60),
            "All 288 looked at in 22 minutes, about 4.6 seconds a photo."
        )
    }

    /// The Session's clock only timed this sitting, so it never claims a pace for the whole month.
    func testAMonthFinishedOverSeveralSittingsOnlyTimesThisOne() {
        XCTAssertEqual(
            CullPace.sentence(reviewed: 288, total: 288, lookedAtNow: 120, elapsed: 9 * 60),
            "All 288 looked at, 120 of them in 9 minutes, about 4.5 seconds a photo."
        )
        XCTAssertEqual(
            CullPace.sentence(reviewed: 40, total: 288, lookedAtNow: 40, elapsed: 30),
            "40 of 288 looked at in under a minute, about 0.8 seconds a photo."
        )
    }

    func testNothingTimedSaysOnlyHowFarTheMonthIs() {
        XCTAssertEqual(CullPace.sentence(reviewed: 12, total: 12, lookedAtNow: 0, elapsed: 50), "All 12 looked at.")
        XCTAssertEqual(CullPace.sentence(reviewed: 1, total: 1, lookedAtNow: 0, elapsed: 0), "The one photo looked at.")
        XCTAssertEqual(CullPace.sentence(reviewed: 3, total: 12, lookedAtNow: 0, elapsed: 0), "3 of 12 looked at.")
    }

    func testDurationsAndPerPhotoTimesReadAsWords() {
        XCTAssertEqual(CullPace.duration(59), "under a minute")
        XCTAssertEqual(CullPace.duration(80), "1 minute")
        XCTAssertEqual(CullPace.duration(60 * 60), "1 hour")
        XCTAssertEqual(CullPace.duration(65 * 60), "1 hour 5 minutes")
        XCTAssertEqual(CullPace.perPhoto(1), "1 second")
        XCTAssertEqual(CullPace.perPhoto(12.4), "12 seconds")
    }

    // MARK: - The next month

    private func summary(_ month: String, local: Int, unreviewedLocal: Int, reviewed: Int) -> ScopeSummary {
        ScopeSummary(
            month: month, serverCount: nil, cursorIndex: 0, lastSyncAt: nil, markedDoneAt: nil,
            discardRequestedAt: nil, discardingSince: nil, assetCount: local, reviewableCount: local,
            localCount: local, unreviewedLocalCount: unreviewedLocal, queuedCount: 0, failedCount: 0,
            reviewedCount: reviewed, favouriteCount: 0, pendingCount: 0, conflictCount: 0,
            missingCount: 0, bytes: 0, lastReviewedAt: nil
        )
    }

    func testAMonthAlreadyStartedComesBeforeAFreshOne() {
        let summaries = [
            summary("2026-07", local: 288, unreviewedLocal: 0, reviewed: 288),
            summary("2026-06", local: 351, unreviewedLocal: 351, reviewed: 0),
            summary("2026-03", local: 412, unreviewedLocal: 211, reviewed: 201),
        ]
        XCTAssertEqual(
            NextMonth.pick(from: summaries, after: MonthKey("2026-07")),
            NextMonth.Pick(month: MonthKey("2026-03")!, left: 211)
        )
    }

    func testFreshMonthsGoNewestFirstAndTheMonthJustCulledIsNeverOffered() {
        let summaries = [
            summary("2026-05", local: 10, unreviewedLocal: 10, reviewed: 0),
            summary("2026-07", local: 288, unreviewedLocal: 5, reviewed: 100),
            summary("2026-06", local: 351, unreviewedLocal: 351, reviewed: 0),
        ]
        XCTAssertEqual(NextMonth.pick(from: summaries, after: MonthKey("2026-07"))?.month, MonthKey("2026-06"))
    }

    func testNothingLeftOnThisPhoneOffersNothing() {
        let summaries = [
            summary("2026-07", local: 288, unreviewedLocal: 0, reviewed: 288),
            summary("2026-04", local: 0, unreviewedLocal: 0, reviewed: 0),
        ]
        XCTAssertNil(NextMonth.pick(from: summaries, after: MonthKey("2026-07")))
    }

    // MARK: - The push line

    func testOfflineChangesWaitCalmlyAndGoOnTheirOwn() {
        let line = PushLine.make(pending: 12, pushing: false, network: .offline)
        XCTAssertEqual(line.title, "12 changes wait for the network. They go on their own.")
        XCTAssertEqual(line.detail, "Saved on this phone. Leaving the app does not lose them.")
        XCTAssertFalse(line.offersPush, "no button that cannot work right now")

        let one = PushLine.make(pending: 1, pushing: false, network: .offline)
        XCTAssertEqual(one.title, "1 change waits for the network. It goes on its own.")
    }

    func testAServerAwayIsNamedAsTheServer() {
        var away = NetworkStatus.wifi
        away.server = .unreachable
        XCTAssertEqual(
            PushLine.make(pending: 3, pushing: false, network: away).title,
            "3 changes wait for your server. They go on their own."
        )
    }

    func testOnlineChangesOfferThePushAndNothingWaitingSaysSo() {
        let line = PushLine.make(pending: 1, pushing: false, network: .wifi)
        XCTAssertEqual(line.title, "1 change to push.")
        XCTAssertEqual(line.detail, "It also goes on its own when you close the viewer.")
        XCTAssertTrue(line.offersPush)
        XCTAssertEqual(PushLine.make(pending: 0, pushing: false, network: .offline).title, "All on Immich.")
        XCTAssertEqual(PushLine.make(pending: 4, pushing: true, network: .wifi).title, "Pushing 4 changes.")
    }

    // MARK: - The catch-up card

    func testCaughtUpWhileItStillComesDown() {
        let line = ArrivalLine.make(month: "July", here: 88, total: 288, hold: .none)
        XCTAssertEqual(line.position, "You are at the last photo that has arrived: 88 of 288.")
        XCTAssertEqual(line.title, "The other 200 are on their way and continue in the background.")
        XCTAssertEqual(line.next, "They appear here as they land, and this card steps aside.")
        XCTAssertFalse(line.waiting)
    }

    func testCaughtUpWhileTheDownloadWaitsSaysWhatItWaitsFor() {
        let line = ArrivalLine.make(month: "July", here: 88, total: 288, hold: .network)
        XCTAssertEqual(line.title, "Waiting for network. The other 200 come down on their own.")
        XCTAssertEqual(line.next, "Nothing more to cull until July arrives.")
        XCTAssertTrue(line.waiting)
    }

    func testWhatHoldsTheDownload() {
        var away = NetworkStatus.wifi
        away.server = .unreachable
        XCTAssertEqual(ArrivalLine.hold(downloading: true, network: .wifi, wifiOnly: true), .none)
        XCTAssertEqual(ArrivalLine.hold(downloading: false, network: .offline, wifiOnly: false), .network)
        XCTAssertEqual(ArrivalLine.hold(downloading: false, network: away, wifiOnly: false), .server)
        XCTAssertEqual(ArrivalLine.hold(downloading: false, network: .cellular, wifiOnly: true), .wifi)
        XCTAssertEqual(ArrivalLine.hold(downloading: false, network: .wifi, wifiOnly: true), .paused)
    }
}
