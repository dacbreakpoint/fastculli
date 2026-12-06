import XCTest
@testable import FastCulli

/// The chip's one word for the network, and the queue strip's sentences for changes that wait.
/// Never red, never orange: the words are the whole signal, so they are the contract.
final class ConnectionTests: XCTestCase {

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// 2026-10-12 08:42 UTC.
    private let now = Date(timeIntervalSince1970: 1_791_794_520)

    private func connection(
        _ status: NetworkStatus,
        wifiOnly: Bool = true,
        pushing: Bool = false,
        syncing: Bool = false,
        lastSyncedAt: Date? = nil
    ) -> Connection {
        Connection(status: status, wifiOnly: wifiOnly, pushing: pushing, syncing: syncing, lastSyncedAt: lastSyncedAt)
    }

    func testTheFirstSyncSaysSoInsteadOfOnline() {
        XCTAssertEqual(connection(.wifi, syncing: true).title(now: now, calendar: calendar), "Syncing…")
        let earlier = now.addingTimeInterval(-120)
        XCTAssertTrue(
            connection(.wifi, syncing: true, lastSyncedAt: earlier).title(now: now, calendar: calendar).hasPrefix("Synced "),
            "once a sync has finished, the chip keeps its time while the next one runs"
        )
        XCTAssertEqual(connection(.offline, syncing: true), .offline)
    }

    func testEveryNetworkHasOneWord() {
        XCTAssertEqual(connection(.offline).title(now: now, calendar: calendar), "Offline")
        XCTAssertEqual(connection(NetworkStatus(online: true, server: .unreachable)).title(now: now, calendar: calendar), "Server away")
        XCTAssertEqual(connection(NetworkStatus(online: true, server: .reachable, patchy: true)).title(now: now, calendar: calendar), "Patchy network")
        XCTAssertEqual(connection(.cellular).title(now: now, calendar: calendar), "Wi-Fi only")
        XCTAssertEqual(connection(.cellular, wifiOnly: false), .synced(at: nil))
        XCTAssertEqual(connection(.wifi, pushing: true).title(now: now, calendar: calendar), "Pushing…")
        XCTAssertEqual(connection(.wifi).title(now: now, calendar: calendar), "Online", "nothing finished yet to date it by")
    }

    func testSyncedSaysWhen() {
        let earlier = now.addingTimeInterval(-120)
        XCTAssertTrue(connection(.wifi, lastSyncedAt: earlier).title(now: now, calendar: calendar).hasPrefix("Synced "))
        XCTAssertEqual(
            connection(.wifi, lastSyncedAt: earlier).title(now: now, calendar: calendar),
            "Synced \(ClockText.time(earlier))"
        )
        let lastWeek = now.addingTimeInterval(-6 * 86_400)
        XCTAssertEqual(
            connection(.wifi, lastSyncedAt: lastWeek).title(now: now, calendar: calendar),
            "Synced \(MonthText.day(lastWeek))"
        )
    }

    func testOfflineWinsOverEverythingAndTheServerOverAPush() {
        XCTAssertEqual(connection(.offline, pushing: true), .offline)
        XCTAssertEqual(connection(NetworkStatus(online: true, server: .unreachable), pushing: true), .serverAway)
    }

    func testOnlyOfflineAndAnAbsentServerHoldChanges() {
        XCTAssertTrue(Connection.offline.holdsChanges)
        XCTAssertTrue(Connection.serverAway.holdsChanges)
        XCTAssertFalse(Connection.wifiOnly.holdsChanges, "a push is a few kilobytes and goes on cellular")
        XCTAssertFalse(Connection.patchy.holdsChanges)
    }

    // MARK: - The queue strip

    private func line(_ connection: Connection, pending: Int = 12, lastPushedAt: Date? = nil) -> QueueLine? {
        QueueLine.make(
            connection: connection,
            pending: pending,
            lastPushedAt: lastPushedAt,
            now: now,
            host: "photos.home.lan",
            device: "phone",
            calendar: calendar
        )
    }

    func testNothingWaitingIsNoStrip() {
        XCTAssertNil(line(.offline, pending: 0))
        XCTAssertNil(line(.synced(at: nil)), "online, the changes go on their own")
        XCTAssertNil(line(.wifiOnly), "on cellular too")
    }

    func testOfflineChangesWaitAndSayWhenImmichLastHeardFromUs() {
        let pushed = now.addingTimeInterval(-28 * 60)
        let line = line(.offline, lastPushedAt: pushed)

        XCTAssertEqual(line?.lead, "12 changes wait for the network.")
        XCTAssertEqual(line?.rest, "They go on their own.")
        XCTAssertEqual(
            line?.detail,
            "Last on Immich today at \(ClockText.time(pushed)). Everything you hearted is saved on this phone."
        )
        XCTAssertEqual(line?.offersTryAgain, false)
        XCTAssertEqual(self.line(.offline)?.detail, "Everything you hearted is saved on this phone.")
    }

    func testTheOtherWaysChangesWait() {
        XCTAssertEqual(line(.patchy)?.lead, "12 changes go out as the signal allows.")
        XCTAssertEqual(line(.pushing)?.lead, "Pushing 12 changes to Immich…")
        let away = line(.serverAway)
        XCTAssertEqual(away?.lead, "12 changes wait for your server.")
        XCTAssertEqual(away?.detail, "photos.home.lan does not answer. Check Tailscale or your home VPN — FastCulli retries automatically.")
        XCTAssertEqual(away?.offersTryAgain, true)
    }

    func testConnectingAndSlowConnectingTransitionsAndVpnCopy() {
        let probing = NetworkStatus(online: true, server: .unknown, checkingServer: true)
        XCTAssertEqual(connection(probing), .connecting)
        XCTAssertEqual(connection(probing).title(now: now, calendar: calendar), "Connecting…")

        let slow = NetworkStatus(online: true, server: .unknown, checkingServer: true, slowConnecting: true)
        XCTAssertEqual(connection(slow), .slowConnecting)
        XCTAssertEqual(connection(slow).title(now: now, calendar: calendar), "Slow connection…")

        // Background retries while already unreachable must not flicker the chip back to Connecting.
        let retryingWhileDown = NetworkStatus(online: true, server: .unreachable, checkingServer: true, slowConnecting: true)
        XCTAssertEqual(connection(retryingWhileDown), .serverAway)

        // Public domain routed via Tailscale/VPN gets VPN-aware guidance when no VPN is active.
        let publicLeadNoVPN = Connection.serverAway.lead(host: "photos.example.com", usesVPN: false)
        XCTAssertTrue(publicLeadNoVPN.contains("no VPN is active"))
        XCTAssertTrue(publicLeadNoVPN.contains("Tailscale"))

        let publicLeadWithVPN = Connection.serverAway.lead(host: "photos.example.com", usesVPN: true)
        XCTAssertTrue(publicLeadWithVPN.contains("VPN is active"))

        let slowLeadNoVPN = Connection.slowConnecting.lead(host: "photos.example.com", usesVPN: false)
        XCTAssertTrue(slowLeadNoVPN.contains("no VPN is active"))
    }

    // MARK: - Clock and counts

    func testWhenSomethingHappenedIsSaidTheShortWay() {
        XCTAssertTrue(ClockText.when(now.addingTimeInterval(-60), now: now, calendar: calendar).hasPrefix("today at "))
        XCTAssertTrue(ClockText.when(now.addingTimeInterval(-86_400), now: now, calendar: calendar).hasPrefix("yesterday at "))
        XCTAssertTrue(ClockText.when(now.addingTimeInterval(-5 * 86_400), now: now, calendar: calendar).hasPrefix("on "))
    }

    func testTheHeartCountOverABarFitsFourCharacters() {
        XCTAssertEqual(MonthRibbon.shortCount(61), "61")
        XCTAssertEqual(MonthRibbon.shortCount(999), "999")
        XCTAssertEqual(MonthRibbon.shortCount(1_000), "1k")
        XCTAssertEqual(MonthRibbon.shortCount(1_249), "1.2k")
        XCTAssertEqual(MonthRibbon.shortCount(12_400), "12.4k")
    }
}
