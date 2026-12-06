import Foundation
import Observation

/// What the app knows about its way to the server, as one value: whether the device has a
/// network, what kind, and whether the server itself answers. The app layer reads this instead
/// of the device's monitors, so every "may this run now" question can be asked in a test with a
/// status the test sets.
struct NetworkStatus: Sendable, Equatable {
    enum Server: Sendable, Equatable {
        /// Nothing asked yet, or nothing configured to ask.
        case unknown
        case reachable
        /// The last request, or the last ping, could not connect.
        case unreachable
    }

    var online: Bool
    /// Cellular or a personal hotspot: the path costs money.
    var expensive: Bool = false
    /// Low Data Mode is on.
    var constrained: Bool = false
    /// Active path routes over a VPN / tunnel interface (such as Tailscale).
    var usesVPN: Bool = false
    var server: Server = .unknown
    /// A liveness check (`GET /api/server/ping`) is currently in flight.
    var checkingServer: Bool = false
    /// The in-flight liveness check has waited past the slow-connection threshold with no answer.
    var slowConnecting: Bool = false
    /// The way to the server dropped and came back more than once in the last few minutes: a
    /// train between stations. Everything still runs; the screens say it calmly.
    var patchy: Bool = false

    var serverUnreachable: Bool { server == .unreachable }

    /// A request has a chance: there is a network, and the server has not said it is gone.
    var mayReachServer: Bool { online && !serverUnreachable }

    static let wifi = NetworkStatus(online: true, server: .reachable)
    static let cellular = NetworkStatus(online: true, expensive: true, server: .reachable)
    static let offline = NetworkStatus(online: false)

    /// How long a drop counts towards "patchy".
    static let patchyWindow: TimeInterval = 10 * 60

    /// Two drops inside the window make a patchy way to the server; one is a tunnel. Only while
    /// the way is up again: down, it is plainly offline or the server is away.
    static func isPatchy(drops: [Date], now: Date, window: TimeInterval = patchyWindow) -> Bool {
        drops.filter { now.timeIntervalSince($0) <= window }.count >= 2
    }
}

/// Where the app reads the network status, and hears when it changes.
@MainActor
protocol NetworkStatusSource: AnyObject {
    var status: NetworkStatus { get }
    /// Called with the old and the new status after every change, in the order observers were
    /// added. Nothing is ever removed: the observers live as long as the app.
    func observe(_ observer: @escaping @MainActor (_ old: NetworkStatus, _ new: NetworkStatus) -> Void)
}

/// The real device: `Reachability` for the network, `ServerHealth` for the server. Both stay
/// where they are for the screens that draw them (the connection banner, its Retry); this only
/// folds them into one value and one stream of changes.
@MainActor
@Observable
final class DeviceNetworkStatus: NetworkStatusSource {
    let reachability: Reachability
    let serverHealth: ServerHealth

    @ObservationIgnored private var observers: [@MainActor (NetworkStatus, NetworkStatus) -> Void] = []
    @ObservationIgnored private var last: NetworkStatus
    /// Every time the way to the server went, for `patchy`. Observed, so the chip redraws when
    /// a drop ages out of the window.
    private var drops: [Date] = []
    @ObservationIgnored private var expiry: Task<Void, Never>?

    init(reachability: Reachability, serverHealth: ServerHealth) {
        self.reachability = reachability
        self.serverHealth = serverHealth
        self.last = NetworkStatus(online: true)
        self.last = status
        reachability.onChange = { [weak self] in self?.changed() }
        serverHealth.onChange = { [weak self] in self?.changed() }
    }

    /// Read live, so a view that reads it is redrawn when either monitor moves.
    var status: NetworkStatus {
        var status = NetworkStatus(
            online: reachability.isOnline,
            expensive: reachability.isExpensive,
            constrained: reachability.isConstrained,
            usesVPN: reachability.usesVPN,
            server: Self.server(serverHealth.state),
            checkingServer: serverHealth.checking,
            slowConnecting: serverHealth.isSlowConnecting
        )
        status.patchy = status.mayReachServer && NetworkStatus.isPatchy(drops: drops, now: Date())
        return status
    }

    func observe(_ observer: @escaping @MainActor (NetworkStatus, NetworkStatus) -> Void) {
        observers.append(observer)
    }

    private func changed() {
        if last.mayReachServer, !(reachability.isOnline && !serverHealth.isUnreachable) {
            drops.append(Date())
            drops.removeAll { Date().timeIntervalSince($0) > NetworkStatus.patchyWindow }
            scheduleExpiry()
        }
        let new = status
        let old = last
        guard new != old else { return }
        last = new
        for observer in observers { observer(old, new) }
    }

    /// "Patchy" ends on its own once the drops are older than the window, without the network
    /// moving again, so one wake-up re-reads the status when the oldest one ages out.
    private func scheduleExpiry() {
        expiry?.cancel()
        guard let oldest = drops.first else { return }
        let delay = max(1, NetworkStatus.patchyWindow - Date().timeIntervalSince(oldest))
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.drops.removeAll { Date().timeIntervalSince($0) > NetworkStatus.patchyWindow }
            self.changed()
            if !self.drops.isEmpty { self.scheduleExpiry() }
        }
    }

    private static func server(_ state: ServerHealth.State) -> NetworkStatus.Server {
        switch state {
        case .unknown: return .unknown
        case .reachable: return .reachable
        case .unreachable: return .unreachable
        }
    }
}
