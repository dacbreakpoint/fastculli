import XCTest
@testable import FastCulli

/// The status strip shows one event: the newest, and only while it is young.
final class HomeStatusTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ text: String, secondsAgo: TimeInterval, tone: StatusEvent.Tone = .plain) -> StatusEvent {
        StatusEvent(text: text, tone: tone, at: now.addingTimeInterval(-secondsAgo))
    }

    func testTheNewestEventWinsWhateverItsSource() {
        let downloaded = event("12 previews downloaded.", secondsAgo: 90)
        let pushed = event("Pushed 1 heart.", secondsAgo: 5)

        XCTAssertEqual(HomeStatus.latest([downloaded, pushed], now: now), pushed)
        XCTAssertEqual(HomeStatus.latest([pushed, downloaded], now: now), pushed, "order of the sources does not matter")
    }

    func testAnErrorIsNotKeptAboveANewerSuccess() {
        let failed = event("Download run failed.", secondsAgo: 60, tone: .bad)
        let later = event("12 previews downloaded.", secondsAgo: 10)

        XCTAssertEqual(HomeStatus.latest([failed, later], now: now), later)
    }

    func testAnOldEventIsLetGo() {
        let stale = event("Pushed 1 heart.", secondsAgo: HomeStatus.maxAge + 1)

        XCTAssertNil(HomeStatus.latest([stale], now: now))
        XCTAssertEqual(HomeStatus.latest([stale, nil], now: now), nil)
    }

    func testNothingIsNothing() {
        XCTAssertNil(HomeStatus.latest([nil, nil], now: now))
        XCTAssertNil(HomeStatus.latest([], now: now))
    }
}
