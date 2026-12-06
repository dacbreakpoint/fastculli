import XCTest
@testable import FastCulli

/// Whether previews an earlier run left queued continue on their own, and which network change
/// is the trigger for it.
final class ResumePolicyTests: XCTestCase {

    private func decide(
        enabled: Bool = true,
        configured: Bool = true,
        busy: Bool = false,
        queued: Int = 6,
        network: NetworkStatus = .wifi,
        wifiOnly: Bool = true
    ) -> ResumePolicy.Decision {
        ResumePolicy.decide(
            enabled: enabled,
            configured: configured,
            busy: busy,
            queued: queued,
            network: network,
            wifiOnly: wifiOnly
        )
    }

    func testQueuedPreviewsOnWiFiResume() {
        XCTAssertEqual(decide(), .run)
        XCTAssertTrue(decide().runs)
    }

    func testEveryReasonNotToIsItsOwnCase() {
        XCTAssertEqual(decide(enabled: false), .turnedOff)
        XCTAssertEqual(decide(configured: false), .notConfigured)
        XCTAssertEqual(decide(busy: true), .busy)
        XCTAssertEqual(decide(queued: 0), .nothingQueued)
        XCTAssertEqual(decide(network: .offline), .offline)
        XCTAssertEqual(decide(network: NetworkStatus(online: true, server: .unreachable)), .serverUnreachable)
        XCTAssertEqual(decide(network: .cellular), .wouldUseCellular)
    }

    func testCellularIsFineOnceWiFiOnlyIsOff() {
        XCTAssertEqual(decide(network: .cellular, wifiOnly: false), .run)
    }

    func testWiFiOnlyIsAboutCostNotAboutLowDataMode() {
        XCTAssertEqual(decide(network: NetworkStatus(online: true, constrained: true, server: .reachable)), .run)
    }

    func testWhatQueuedPreviewsWaitForIsNamedOnce() {
        XCTAssertEqual(ResumePolicy.wait(network: .offline, wifiOnly: true), .network)
        XCTAssertEqual(
            ResumePolicy.wait(network: NetworkStatus(online: true, server: .unreachable), wifiOnly: true),
            .server
        )
        XCTAssertEqual(ResumePolicy.wait(network: .cellular, wifiOnly: true), .wifi)
        XCTAssertNil(ResumePolicy.wait(network: .cellular, wifiOnly: false))
        XCTAssertNil(ResumePolicy.wait(network: .wifi, wifiOnly: true))
        XCTAssertNil(
            ResumePolicy.wait(network: NetworkStatus(online: true, server: .reachable, patchy: true), wifiOnly: true),
            "a patchy network still downloads"
        )
    }

    func testOneDropIsATunnelAndTwoArePatchy() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(NetworkStatus.isPatchy(drops: [], now: now))
        XCTAssertFalse(NetworkStatus.isPatchy(drops: [now.addingTimeInterval(-60)], now: now))
        XCTAssertTrue(NetworkStatus.isPatchy(drops: [now.addingTimeInterval(-300), now.addingTimeInterval(-60)], now: now))
        XCTAssertFalse(
            NetworkStatus.isPatchy(drops: [now.addingTimeInterval(-900), now.addingTimeInterval(-60)], now: now),
            "a drop older than the window has had its say"
        )
    }

    func testTheNetworkComingBackIsTheTrigger() {
        XCTAssertTrue(ResumePolicy.waitLifted(from: .offline, to: .wifi, wifiOnly: true))
        XCTAssertTrue(ResumePolicy.waitLifted(from: .offline, to: NetworkStatus(online: true), wifiOnly: true))
        XCTAssertTrue(ResumePolicy.waitLifted(from: .offline, to: .cellular, wifiOnly: false))
    }

    func testWiFiAfterCellularIsTheTriggerWhenPreviewsWaitForIt() {
        XCTAssertTrue(ResumePolicy.waitLifted(from: .cellular, to: .wifi, wifiOnly: true), "the train reached a station")
        XCTAssertFalse(ResumePolicy.waitLifted(from: .cellular, to: .wifi, wifiOnly: false), "nothing waited for it")
    }

    func testNothingElseIsATrigger() {
        XCTAssertFalse(ResumePolicy.waitLifted(from: .wifi, to: .offline, wifiOnly: true), "going into the tunnel")
        XCTAssertFalse(ResumePolicy.waitLifted(from: .wifi, to: .cellular, wifiOnly: false), "online all along")
        XCTAssertFalse(ResumePolicy.waitLifted(from: .offline, to: .cellular, wifiOnly: true), "still waits for Wi-Fi")
        XCTAssertFalse(
            ResumePolicy.waitLifted(from: .offline, to: NetworkStatus(online: true, server: .unreachable), wifiOnly: true),
            "the server still has to answer; that is a trigger of its own"
        )
        XCTAssertFalse(
            ResumePolicy.waitLifted(from: NetworkStatus(online: true, server: .unreachable), to: .wifi, wifiOnly: true),
            "the server answering again is the automatic sync's trigger"
        )
    }
}
