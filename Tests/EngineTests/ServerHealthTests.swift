import Foundation
import XCTest
@testable import FastCulli

/// Whether the server answers, asked through the fake: a ping that answers, a ping that cannot
/// connect, a request of the app's own that learns the same thing, and the retry loop.
@MainActor
final class ServerHealthTests: EngineTestCase {

    private func health(retryInterval: TimeInterval = 60) -> ServerHealth {
        let health = ServerHealth(now: { Self.fixedNow })
        health.retryInterval = retryInterval
        health.makeClient = { [weak self] in self?.server.makeClient() }
        return health
    }

    private func pings() -> Int {
        server.requests(matching: "/api/server/ping").count
    }

    /// Wait for something that arrives on the main actor a hop or two later.
    private func eventually(
        timeout: TimeInterval = 3,
        _ condition: @escaping @MainActor () -> Bool,
        _ message: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), message, file: file, line: line)
    }

    func testAPingThatAnswersMeansReachable() async {
        let health = health()

        let state = await health.check()

        XCTAssertEqual(state, .reachable)
        XCTAssertTrue(health.isReachable)
        XCTAssertEqual(pings(), 1)
        XCTAssertEqual(health.regainedCount, 0, "the first answer after launch is not a comeback")
    }

    func testNothingConfiguredMeansNothingToAsk() async {
        let health = health()
        health.makeClient = { nil }

        let state = await health.check()

        XCTAssertEqual(state, .unknown)
        XCTAssertEqual(pings(), 0)
    }

    func testASilentServerIsUnreachableAndComesBackOnTheNextCheck() async {
        let health = health()
        var regained = 0
        health.onRegained = { regained += 1 }
        server.inject(.transportError, forPathContaining: "/api/server/ping", times: 1)

        let down = await health.check()

        guard case .unreachable(let reason, let since) = down else {
            return XCTFail("expected unreachable, got \(down)")
        }
        XCTAssertFalse(reason.isEmpty, "the banner shows what the transport said")
        XCTAssertEqual(since, Self.fixedNow)
        XCTAssertEqual(health.unreachableReason, reason)
        XCTAssertEqual(regained, 0)

        let up = await health.check()

        XCTAssertEqual(up, .reachable)
        XCTAssertEqual(regained, 1, "coming back fires once")
        XCTAssertEqual(health.regainedCount, 1)
        XCTAssertEqual(pings(), 2)
    }

    func testAnErrorFromTheServerStillMeansItIsThere() async {
        let health = health()
        server.inject(.status(500), forPathContaining: "/api/server/ping", times: 1)

        let state = await health.check()

        XCTAssertEqual(state, .reachable, "a 500 is a server answering; the error strip is for that")
    }

    func testARequestOfTheAppsOwnTellsHealthWithoutAPing() async throws {
        let health = health()
        var client = server.makeClient()
        client.observer = { outcome in
            Task { @MainActor in health.note(outcome) }
        }
        server.inject(.transportError, forPathContaining: "/api/search/statistics", times: 1)

        do {
            _ = try await client.searchStatistics(filter: SearchRequest.monthFilter(thisMonth))
            XCTFail("the injected transport error should surface")
        } catch let error as ImmichError {
            XCTAssertTrue(error.isTransport)
        }

        await eventually({ health.isUnreachable }, "a request that could not connect raises the banner")
        XCTAssertEqual(pings(), 0, "no ping was needed to know")

        // The first request that gets through takes it down again.
        _ = try await client.searchStatistics(filter: SearchRequest.monthFilter(thisMonth))
        await eventually({ health.isReachable }, "a request that got through clears the banner")
        XCTAssertEqual(health.regainedCount, 1)
    }

    func testItKeepsAskingWhileTheServerIsSilent() async {
        let health = health(retryInterval: 0.05)
        var regained = 0
        health.onRegained = { regained += 1 }
        // The first check and the first retry fail; the second retry gets through.
        server.inject(.transportError, forPathContaining: "/api/server/ping", times: 2)

        let down = await health.check()
        XCTAssertTrue(down != .reachable)

        await eventually({ health.isReachable }, "the retry loop should find the server again")
        XCTAssertEqual(pings(), 3)
        XCTAssertEqual(regained, 1)

        // Reachable again: the loop is over, nothing keeps pinging.
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(pings(), 3, "a reachable server is not pinged on a timer")
    }

    func testWithoutANetworkTheLoopWaitsInsteadOfAsking() async {
        let health = health(retryInterval: 0.05)
        health.hasNetwork = { false }
        server.inject(.transportError, forPathContaining: "/api/server/ping", times: 1)

        _ = await health.check()
        XCTAssertTrue(health.isUnreachable)

        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(pings(), 1, "no network, no pings; the network coming back asks by itself")
    }

    func testResetForgetsTheOldServer() async {
        let health = health(retryInterval: 0.05)
        server.inject(.transportError, forPathContaining: "/api/server/ping")

        _ = await health.check()
        XCTAssertTrue(health.isUnreachable)

        health.reset()
        let asked = pings()

        XCTAssertEqual(health.state, .unknown)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(pings(), asked, "reset ends the retry loop")
    }

    func testWarmupRetryRecoversBeforeReportingUnreachable() async {
        let health = health()
        health.warmupRetryDelay = 0.05
        server.inject(.transportError, forPathContaining: "/api/server/ping", times: 1)

        let state = await health.check()

        XCTAssertEqual(state, .reachable, "warm-up retry absorbs brief Tailscale/VPN wake-up failures")
        XCTAssertEqual(pings(), 2)
        XCTAssertEqual(health.regainedCount, 0, "never flashed unreachable")
    }

    func testWarmupRetrySkippedWhenVpnRequiredAndInactive() async {
        let health = health()
        health.warmupRetryDelay = 0.05
        health.warmupRetryRequiresVPN = true
        health.isVPNActive = { false }
        server.inject(.transportError, forPathContaining: "/api/server/ping", times: 1)

        let state = await health.check()

        XCTAssertTrue(health.isUnreachable, "without VPN active, skip warm-up retry so Tailscale-off fails fast")
        XCTAssertNotEqual(state, .reachable)
        XCTAssertEqual(pings(), 1)
    }

    func testWarmupRetryRunsWhenVpnRequiredAndActive() async {
        let health = health()
        health.warmupRetryDelay = 0.05
        health.warmupRetryRequiresVPN = true
        health.isVPNActive = { true }
        server.inject(.transportError, forPathContaining: "/api/server/ping", times: 1)

        let state = await health.check()

        XCTAssertEqual(state, .reachable, "with VPN active, warm-up retry absorbs tunnel wake-up")
        XCTAssertEqual(pings(), 2)
    }

    func testSlowConnectingFlagTripsWhilePingWaitsAndClearsOnCompletion() async {
        let health = health()
        health.slowConnectThreshold = 0.05
        server.inject(.delay(0.25), forPathContaining: "/api/server/ping", times: 1)

        let checkTask = Task { await health.check() }
        await eventually({ health.isSlowConnecting }, "slow-connect indicator should activate past threshold")
        let finalState = await checkTask.value

        XCTAssertEqual(finalState, .reachable)
        XCTAssertFalse(health.isSlowConnecting, "slow-connect indicator must clear once ping finishes")
        XCTAssertFalse(health.checking)
    }

    func testPrivateAndTailscaleHostDetection() {
        XCTAssertTrue(ImmichClient.isPrivateOrTailscaleHost("photos.tail1234.ts.net"))
        XCTAssertTrue(ImmichClient.isPrivateOrTailscaleHost("100.88.12.4"))
        XCTAssertTrue(ImmichClient.isPrivateOrTailscaleHost("192.168.1.25"))
        XCTAssertTrue(ImmichClient.isPrivateOrTailscaleHost("immich.local"))
        XCTAssertFalse(ImmichClient.isPrivateOrTailscaleHost("photos.example.com"))
    }
}
