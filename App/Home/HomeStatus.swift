import Foundation

/// One thing that just happened, for the status strip: a run's summary, a push's result, an
/// error. The strip shows the newest of these and nothing older, so "12 previews downloaded."
/// no longer sits above "Pushed 1 heart." an hour later. The log keeps the history.
struct StatusEvent: Equatable, Sendable {
    enum Tone: Equatable, Sendable { case plain, bad }

    var text: String
    var tone: Tone
    var at: Date
}

enum HomeStatus {
    /// An event older than this has had its say; the strip lets it go.
    static let maxAge: TimeInterval = 15 * 60

    /// The newest of the events, or nil when there is none young enough to show.
    static func latest(_ events: [StatusEvent?], now: Date, maxAge: TimeInterval = maxAge) -> StatusEvent? {
        events
            .compactMap { $0 }
            .filter { now.timeIntervalSince($0.at) <= maxAge }
            .max { $0.at < $1.at }
    }
}
