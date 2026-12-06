import XCTest
@testable import FastCulli

/// Whether a push nobody asked for goes out, as a table. Offline it could only fail and write a
/// red line; on cellular it goes, because a heart is a few bytes.
final class AutoPushPolicyTests: XCTestCase {

    private func decide(
        configured: Bool = true,
        pending: Int = 3,
        network: NetworkStatus = .wifi
    ) -> AutoPushPolicy.Decision {
        AutoPushPolicy.decide(configured: configured, pending: pending, network: network)
    }

    func testPendingChangesOnWiFiPush() {
        XCTAssertEqual(decide(), .run)
        XCTAssertTrue(decide().runs)
    }

    func testPendingChangesOnCellularPushToo() {
        XCTAssertEqual(decide(network: .cellular), .run)
        XCTAssertEqual(decide(network: NetworkStatus(online: true, expensive: true, constrained: true)), .run)
    }

    func testAServerNobodyHasAskedYetIsWorthATry() {
        XCTAssertEqual(decide(network: NetworkStatus(online: true, server: .unknown)), .run)
    }

    func testEveryReasonNotToIsItsOwnCase() {
        XCTAssertEqual(decide(pending: 0), .nothingPending)
        XCTAssertEqual(decide(configured: false), .notConfigured)
        XCTAssertEqual(decide(network: .offline), .offline)
        XCTAssertEqual(decide(network: NetworkStatus(online: true, server: .unreachable)), .serverUnreachable)
    }

    func testOfflineWinsOverAServerThatWasUnreachableBeforeTheTunnel() {
        XCTAssertEqual(decide(network: NetworkStatus(online: false, server: .unreachable)), .offline)
    }
}
