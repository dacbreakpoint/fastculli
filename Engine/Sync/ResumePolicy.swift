import Foundation

/// May the previews an earlier run left queued continue right now?
///
/// A run stops short when the app is left and iOS takes the time back, when the train goes into
/// a tunnel, or when the process dies. What did not land stays queued, and continues on its own
/// the moment there is a way to the server, separately from the automatic sync: the user asked
/// for these, so turning the automatic look off does not strand them.
enum ResumePolicy {
    enum Decision: Sendable, Equatable {
        case run
        /// `-FastCulliNoAutoSync`: a UI test drives the downloads by hand.
        case turnedOff
        case notConfigured
        /// Another job holds the engines. The coordinator remembers the ask and tries again the
        /// moment that job ends, since the trigger that asked will not come round twice.
        case busy
        case nothingQueued
        case offline
        case serverUnreachable
        /// "Previews over Wi-Fi only" is on and this path costs money.
        case wouldUseCellular

        var runs: Bool { self == .run }
    }

    static func decide(
        enabled: Bool,
        configured: Bool,
        busy: Bool,
        queued: Int,
        network: NetworkStatus,
        wifiOnly: Bool
    ) -> Decision {
        guard enabled else { return .turnedOff }
        guard configured else { return .notConfigured }
        guard !busy else { return .busy }
        guard queued > 0 else { return .nothingQueued }
        guard network.online else { return .offline }
        guard !network.serverUnreachable else { return .serverUnreachable }
        if wifiOnly, network.expensive { return .wouldUseCellular }
        return .run
    }

    /// What queued previews wait for, in the words the panel and the ribbon use: nil when the
    /// network has nothing against a download right now.
    enum Wait: Sendable, Equatable {
        /// No network at all: "Waiting for network".
        case network
        /// A network, but the server does not answer: "Waiting for your server".
        case server
        /// Cellular with previews over Wi-Fi only: "Waiting for Wi-Fi".
        case wifi
    }

    static func wait(network: NetworkStatus, wifiOnly: Bool) -> Wait? {
        guard network.online else { return .network }
        guard !network.serverUnreachable else { return .server }
        if wifiOnly, network.expensive { return .wifi }
        return nil
    }

    /// The trigger: what kept queued previews waiting went away. The network back after a
    /// tunnel, and Wi-Fi after cellular with previews over Wi-Fi only, both count. A server that
    /// answers again after a spell of silence is a trigger of its own (the automatic sync runs
    /// then, and resumes at its end), so it is not a second one here.
    static func waitLifted(from old: NetworkStatus, to new: NetworkStatus, wifiOnly: Bool) -> Bool {
        guard let before = wait(network: old, wifiOnly: wifiOnly) else { return false }
        return before != .server && wait(network: new, wifiOnly: wifiOnly) == nil
    }
}
