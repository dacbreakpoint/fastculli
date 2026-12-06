import Foundation

/// May a push nobody asked for go out right now?
///
/// An automatic push is a trigger, not a request: the app came to the front, the network came
/// back, a Session ended. Offline it could only fail and write a red line, every app switch on
/// the way to work, and the network and the server coming back are triggers of their own. A
/// push the user asks for never comes here: it goes out and says what happened.
///
/// Pushes go on cellular: a heart is a few bytes. "Wi-Fi only" is about previews.
enum AutoPushPolicy {
    enum Decision: Sendable, Equatable {
        case run
        case notConfigured
        /// Nothing pending: an automatic push says nothing when there is nothing to do.
        case nothingPending
        case offline
        /// The phone has a network but the server did not answer the last time it was asked.
        case serverUnreachable

        var runs: Bool { self == .run }
    }

    static func decide(configured: Bool, pending: Int, network: NetworkStatus) -> Decision {
        guard pending > 0 else { return .nothingPending }
        guard configured else { return .notConfigured }
        guard network.online else { return .offline }
        guard !network.serverUnreachable else { return .serverUnreachable }
        return .run
    }
}
