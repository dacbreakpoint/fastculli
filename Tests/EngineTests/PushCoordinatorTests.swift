import XCTest
import GRDB
@testable import FastCulli

/// The push triggers through the app's own wiring: the environment with the fake behind every
/// client and a network status the test sets. What the automatic push does offline, and what a
/// trigger that lands during a push turns into.
final class PushCoordinatorTests: EngineTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        guardAgainstUnjustifiedUnfavourites()
    }

    /// Four photos of this month walked, and a heart set on two of them.
    private func prepare() async throws {
        seedAssets(month: thisMonth, count: 4)
        try await pick([thisMonth])
        _ = try await Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).enumerate(thisMonth)
        try await decide("2026-09-01")
        try await decide("2026-09-02")
        server.resetRecording()
    }

    private func decide(_ id: String) async throws {
        let stamp = now
        try await database.writer.write { db in
            try Verdict(assetId: id, value: .favourite, decidedAt: stamp, push: .pending).save(db)
        }
    }

    private func pushRuns() async throws -> [SyncRun] {
        try await repository.runs().filter { $0.kind == .push }
    }

    func testAnAutomaticPushOfflineSendsNothingAndWritesNoRun() async throws {
        try await prepare()
        let environment = makeEnvironment(network: TestNetworkStatus(.offline))

        await environment.pushCoordinator.push(auto: true)

        XCTAssertTrue(server.requests.isEmpty, "the train has no network: nothing was asked")
        let runs = try await pushRuns()
        XCTAssertTrue(runs.isEmpty, "no SyncRun, so no red line every app switch")
        XCTAssertEqual(environment.pushCoordinator.pendingCount, 2, "both changes wait")
        XCTAssertNil(environment.pushCoordinator.lastMessage)
    }

    func testAnAutomaticPushToAServerThatDoesNotAnswerSendsNothing() async throws {
        try await prepare()
        let environment = makeEnvironment(network: TestNetworkStatus(NetworkStatus(online: true, server: .unreachable)))

        await environment.pushCoordinator.push(auto: true)

        XCTAssertTrue(server.favoriteCalls.isEmpty)
        let runs = try await pushRuns()
        XCTAssertTrue(runs.isEmpty)
    }

    func testAnAutomaticPushOnCellularGoes() async throws {
        try await prepare()
        let environment = makeEnvironment(network: TestNetworkStatus(.cellular))

        await environment.pushCoordinator.push(auto: true)

        XCTAssertEqual(server.favoriteCalls.count, 1)
        XCTAssertEqual(environment.pushCoordinator.pendingCount, 0)
    }

    func testThePushTheUserAsksForGoesEvenWhenTheStatusSaysOffline() async throws {
        try await prepare()
        // The status lags the radio by a moment; a tap is worth the attempt and says what happened.
        let environment = makeEnvironment(network: TestNetworkStatus(.offline))

        await environment.pushCoordinator.push()

        XCTAssertEqual(server.favoriteCalls.count, 1)
        XCTAssertEqual(environment.pushCoordinator.lastMessage, "Pushed 2 hearts.")
    }

    func testAPushThatCarriedChangesIsWhenTheyWereLastOnImmich() async throws {
        try await prepare()
        let environment = makeEnvironment()
        let push: PushCoordinator = environment.pushCoordinator
        await push.refresh()
        XCTAssertNil(push.lastPushedAt, "nothing was ever pushed")

        await push.push()

        XCTAssertEqual(push.lastPushedAt, now)
        XCTAssertEqual(push.lastSyncedAt, now)

        // A relaunch reads it back off the push runs.
        let again = makeEnvironment()
        await again.pushCoordinator.refresh()
        XCTAssertEqual(again.pushCoordinator.lastPushedAt, now)
    }

    func testAPushWithNothingToCarryIsNotALastPush() async throws {
        let environment = makeEnvironment()
        await environment.pushCoordinator.push()

        XCTAssertNil(environment.pushCoordinator.lastPushedAt, "nothing reached Immich")
        XCTAssertEqual(environment.pushCoordinator.lastSyncedAt, now, "but the server was there")
    }

    func testTriggersThatLandDuringAPushRunItOnceMoreAfterwards() async throws {
        try await prepare()
        let environment = makeEnvironment()
        let push: PushCoordinator = environment.pushCoordinator
        server.inject(.delay(0.4), forPathContaining: "/api/assets", method: "PUT", exactPath: true)

        let first = Task { await push.push(auto: true) }
        await waitUntil({ push.busy }, "the first push is out")
        // A heart set while the first push is on the wire, then two triggers in a row: the
        // network came back, and the server answered again.
        try await decide("2026-09-03")
        await push.push(auto: true)
        await push.push(auto: true)
        await first.value

        await waitUntil({ self.server.favoriteCalls.count == 2 && !push.busy }, "the late heart went in a second push")
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(server.favoriteCalls.count, 2, "two triggers, one more push, not two")
        XCTAssertEqual(server.favoriteCalls.last?.ids, ["2026-09-03"])
        let pending = try await repository.pendingVerdictCount()
        XCTAssertEqual(pending, 0)
    }

    func testARemovalWaitingForThePushLeavesAMonthAnotherJobWorksOnAlone() async throws {
        try await prepare()
        let environment = makeEnvironment()
        let blocked = try await DiscardEngine(
            database: database, repository: repository, fileStore: fileStore, dateSource: dateSource
        ).discard(thisMonth)
        XCTAssertEqual(blocked, .blocked(pending: 2))
        // A re-check of the same month is out asking the server when the push comes back.
        server.inject(.delay(0.5), forPathContaining: "/api/search/metadata")
        let sync = environment.syncCoordinator!
        let recheck = Task { await sync.recheck(self.thisMonth) }
        await waitUntil({ sync.state.busy }, "the re-check holds the month")

        await environment.pushCoordinator.push()

        let waiting = try await repository.scope(thisMonth)
        XCTAssertNotNil(waiting?.discardRequestedAt, "no removal races a job on the same month; it waits for the next push")
        await recheck.value

        server.clearInjections()
        try await decide("2026-09-03")
        await environment.pushCoordinator.push()
        let settled = try await repository.scope(thisMonth)
        XCTAssertNil(settled?.discardRequestedAt, "the next confirmed push finishes it")
    }
}
