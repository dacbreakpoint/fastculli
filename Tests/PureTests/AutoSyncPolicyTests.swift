import XCTest
@testable import FastCulli

/// Whether the app goes and looks for new photos by itself, as a table. Every "no" is a case, so
/// the Sync page can say which one it was instead of looking like it did nothing.
final class AutoSyncPolicyTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func decide(
        enabled: Bool = true,
        configured: Bool = true,
        busy: Bool = false,
        online: Bool = true,
        expensivePath: Bool = false,
        wifiOnly: Bool = true,
        lastRunAt: Date? = nil
    ) -> AutoSyncPolicy.Decision {
        AutoSyncPolicy.decide(
            enabled: enabled,
            configured: configured,
            busy: busy,
            online: online,
            expensivePath: expensivePath,
            wifiOnly: wifiOnly,
            lastRunAt: lastRunAt,
            now: now
        )
    }

    func testAFreshLaunchOnWiFiSyncs() {
        XCTAssertEqual(decide(), .run)
        XCTAssertTrue(decide().runs)
    }

    func testEveryReasonNotToIsItsOwnCase() {
        XCTAssertEqual(decide(enabled: false), .turnedOff)
        XCTAssertEqual(decide(configured: false), .notConfigured)
        XCTAssertEqual(decide(busy: true), .busy)
        XCTAssertEqual(decide(online: false), .offline)
        XCTAssertEqual(decide(expensivePath: true), .wouldUseCellular)
    }

    func testWiFiOnlyIsTheOnlyThingThatCaresAboutAnExpensivePath() {
        XCTAssertEqual(decide(expensivePath: true, wifiOnly: false), .run)
    }

    func testOpeningTheAppTwiceInAMinuteDoesNotWalkTheWindowTwice() {
        XCTAssertEqual(decide(lastRunAt: now.addingTimeInterval(-60)), .tooSoon)
        XCTAssertEqual(decide(lastRunAt: now.addingTimeInterval(-AutoSyncPolicy.minimumInterval + 1)), .tooSoon)
        XCTAssertEqual(decide(lastRunAt: now.addingTimeInterval(-AutoSyncPolicy.minimumInterval)), .run)
    }

    func testTurnedOffBeatsEverythingElseSoTheReasonIsNeverMisleading() {
        XCTAssertEqual(decide(enabled: false, configured: false, online: false), .turnedOff)
    }

    // MARK: - steps

    func testAMonthThatWasNeverCountedIsWalkedInFullAndTheRestOnlyAskForChanges() {
        let january = MonthKey(year: 2024, month: 1)
        let february = MonthKey(year: 2024, month: 2)
        let march = MonthKey(year: 2024, month: 3)
        let synced = now.addingTimeInterval(-3600)

        let steps = AutoSyncPolicy.steps(
            months: [march, february, january],
            lastSyncAt: [february: synced, january: synced]
        )

        XCTAssertEqual(steps, [
            .enumerate(march),
            .recheck(february, since: synced),
            .recheck(january, since: synced),
        ])
        XCTAssertEqual(steps.map(\.month), [march, february, january], "the order they were given in")
    }

    func testNoMonthsAskForNothing() {
        XCTAssertEqual(AutoSyncPolicy.steps(months: [], lastSyncAt: [:]), [])
    }

    // MARK: - Which months a look walks

    func testTheCurrentMonthAndEveryMonthOnThisPhoneAreWalkedNewestFirst() {
        let september = MonthKey(year: 2026, month: 9)
        let august = MonthKey(year: 2026, month: 8)
        let june = MonthKey(year: 2026, month: 6)

        let months = AutoSyncPolicy.months(
            current: september,
            keepCurrentMonthFresh: true,
            local: [june, august]
        )

        XCTAssertEqual(months, [september, august, june])
    }

    func testTheCurrentMonthIsNotWalkedTwiceWhenItsPreviewsAreHere() {
        let september = MonthKey(year: 2026, month: 9)

        XCTAssertEqual(
            AutoSyncPolicy.months(current: september, keepCurrentMonthFresh: true, local: [september]),
            [september]
        )
    }

    func testWithoutKeepingThisMonthFreshOnlyTheMonthsOnThisPhoneAreWalked() {
        let september = MonthKey(year: 2026, month: 9)
        let august = MonthKey(year: 2026, month: 8)

        XCTAssertEqual(
            AutoSyncPolicy.months(current: september, keepCurrentMonthFresh: false, local: [august]),
            [august]
        )
        XCTAssertEqual(
            AutoSyncPolicy.months(current: september, keepCurrentMonthFresh: false, local: []),
            [],
            "nothing here and nothing kept fresh is nothing to look for"
        )
    }
}
