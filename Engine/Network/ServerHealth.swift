import Foundation
import Observation

/// Whether the Immich server answers, which is a different question from whether the phone has
/// a network. A server behind a VPN, on a home network or simply switched off leaves
/// `Reachability` satisfied and every request failing with "could not connect". This asks the
/// server, learns from every request the app makes, remembers the answer, and keeps asking
/// while the server is silent so the app can carry on the moment it is back.
@MainActor
@Observable
final class ServerHealth {
    enum State: Equatable, Sendable {
        /// Nothing asked yet, or nothing configured to ask.
        case unknown
        case reachable
        /// The server did not answer; `reason` is what the transport said.
        case unreachable(reason: String, since: Date)
    }

    private(set) var state: State = .unknown {
        didSet { if state != oldValue { onChange?() } }
    }
    /// A ping is in flight.
    private(set) var checking = false {
        didSet { if checking != oldValue { onChange?() } }
    }
    /// True once an in-flight ping has waited past `slowConnectThreshold` without an answer.
    private(set) var isSlowConnecting = false {
        didSet { if isSlowConnecting != oldValue { onChange?() } }
    }
    /// How many times the server has come back after being unreachable. Home watches this to
    /// count and sync again; it never moves on the first answer after launch.
    private(set) var regainedCount = 0
    /// Fires once each time the server answers again after having been unreachable.
    var onRegained: (() -> Void)?
    /// Fires after every change of `state`, `checking`, or `isSlowConnecting`; `DeviceNetworkStatus` listens here.
    var onChange: (() -> Void)?
    /// How long to wait between pings while the server is silent.
    var retryInterval: TimeInterval = 20
    /// How long an in-flight ping may sit unanswered before surfacing "Slow connection…".
    var slowConnectThreshold: TimeInterval = 2.5
    /// Optional grace delay before reporting `.unreachable` on the first check from `.unknown`
    /// (for on-demand VPNs like Tailscale that need 1–3 s to establish a tunnel after phone wake).
    var warmupRetryDelay: TimeInterval = 0
    /// When true, the warm-up retry only runs if `isVPNActive()` is true. Prevents doubling the
    /// timeout when a public domain points to a Tailscale IP while Tailscale is switched off.
    var warmupRetryRequiresVPN = false
    /// The client to ask; nil when nothing is configured. Set by the environment.
    var makeClient: (() -> ImmichClient?)?
    /// Whether the device has a network at all. Without one the server is not asked again until
    /// the network is back, and the word stays with the eyebrow's "offline".
    var hasNetwork: () -> Bool = { true }
    /// Whether the active path currently uses a VPN / tunnel interface (e.g. Tailscale).
    var isVPNActive: () -> Bool = { false }

    private let now: () -> Date
    private var retryTask: Task<Void, Never>?

    init(now: @escaping () -> Date = { Date() }) {
        self.now = now
    }

    var isReachable: Bool { state == .reachable }

    var isUnreachable: Bool {
        if case .unreachable = state { return true }
        return false
    }

    /// What the transport said the last time the server did not answer.
    var unreachableReason: String? {
        if case .unreachable(let reason, _) = state { return reason }
        return nil
    }

    /// Ask the server once with `GET /api/server/ping` (with an optional single warm-up retry when
    /// waking from `.unknown` so on-demand VPNs like Tailscale can finish handshaking before
    /// flashing "Server away"). Any HTTP answer, even an error, means the server is there; only a
    /// failure to connect makes it unreachable.
    @discardableResult
    func check() async -> State {
        guard let client = makeClient?() else {
            state = .unknown
            isSlowConnecting = false
            stopRetrying()
            return state
        }
        guard !checking else { return state }
        checking = true
        isSlowConnecting = false
        let slowTask = Task { [weak self] in
            guard let self, self.slowConnectThreshold > 0 else { return }
            try? await Task.sleep(for: .seconds(self.slowConnectThreshold))
            guard !Task.isCancelled, self.checking else { return }
            self.isSlowConnecting = true
        }
        defer {
            slowTask.cancel()
            isSlowConnecting = false
            checking = false
        }

        let vpnAllowsWarmup = !warmupRetryRequiresVPN || isVPNActive()
        let canWarmupRetry = state == .unknown && warmupRetryDelay > 0 && hasNetwork() && vpnAllowsWarmup
        let firstOutcome = await probe(client)
        if case .unreachable = firstOutcome, canWarmupRetry {
            try? await Task.sleep(for: .seconds(warmupRetryDelay))
            guard !Task.isCancelled else { return state }
            if let freshClient = makeClient?() {
                note(await probe(freshClient))
                return state
            }
        }
        note(firstOutcome)
        return state
    }

    private func probe(_ client: ImmichClient) async -> ImmichClient.Outcome {
        do {
            try await client.ping()
            return .answered
        } catch let error as ImmichError {
            if case .transport(let reason) = error {
                return .unreachable(reason)
            }
            return .answered
        } catch {
            return .unreachable(error.localizedDescription)
        }
    }

    /// What a request just learnt. Every client the environment makes reports here, so a
    /// download failing with "could not connect" raises the banner without a ping of its own,
    /// and the first request that gets through takes it down again.
    func note(_ outcome: ImmichClient.Outcome) {
        switch outcome {
        case .answered:
            markReachable()
        case .unreachable(let reason):
            markUnreachable(reason)
        }
    }

    /// The server address changed, or nothing is configured any more: start from scratch.
    func reset() {
        state = .unknown
        stopRetrying()
    }

    // MARK: - Transitions

    private func markReachable() {
        let wasDown = isUnreachable
        state = .reachable
        stopRetrying()
        if wasDown {
            regainedCount += 1
            onRegained?()
        }
    }

    private func markUnreachable(_ reason: String) {
        if case .unreachable(_, let since) = state {
            state = .unreachable(reason: reason, since: since)
        } else {
            state = .unreachable(reason: reason, since: now())
        }
        scheduleRetry()
    }

    /// One loop for as long as the server is silent: sleep, ask, repeat. `markReachable` and
    /// `reset` end it; the loop also ends by itself when the state moves on without them.
    private func scheduleRetry() {
        guard retryTask == nil else { return }
        retryTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.retryInterval, self?.isUnreachable == true else { break }
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self, self.isUnreachable else { break }
                if self.hasNetwork() {
                    await self.check()
                }
            }
        }
    }

    private func stopRetrying() {
        retryTask?.cancel()
        retryTask = nil
    }
}
