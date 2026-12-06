import Foundation

/// The words the viewer's two closing cards say, kept here so every sentence can be read in a
/// test: the end card when a month is through, and the catch-up card when a Session reaches the
/// last photo of a month that is still coming down.

/// "All 288 looked at in 22 minutes, about 4.6 seconds a photo."
///
/// The clock is the Session's own, so the pace is only claimed for the photos this Session went
/// through. A month finished over three train rides says how far the month is and how fast this
/// sitting went, never a pace for photos it did not time.
enum CullPace {
    static func sentence(reviewed: Int, total: Int, lookedAtNow: Int, elapsed: TimeInterval) -> String {
        let all = total > 0 && reviewed >= total
        let head = all ? (total == 1 ? "The one photo looked at" : "All \(total) looked at") : "\(reviewed) of \(total) looked at"
        guard lookedAtNow > 0, elapsed > 0 else { return head + "." }
        let pace = "\(duration(elapsed)), about \(perPhoto(elapsed / Double(lookedAtNow))) a photo"
        if lookedAtNow >= reviewed {
            return "\(head) in \(pace)."
        }
        return "\(head), \(lookedAtNow) of them in \(pace)."
    }

    /// "under a minute", "1 minute", "22 minutes", "1 hour 5 minutes".
    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds >= 60 else { return "under a minute" }
        let minutes = Int((seconds / 60).rounded())
        guard minutes >= 60 else { return count(minutes, "minute") }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? count(hours, "hour") : "\(count(hours, "hour")) \(count(rest, "minute"))"
    }

    /// One decimal under ten seconds, where the difference is the point; whole seconds above.
    static func perPhoto(_ seconds: TimeInterval) -> String {
        if seconds < 9.95 {
            let text = String(format: "%.1f", seconds)
            return text == "1.0" ? "1 second" : "\(text) seconds"
        }
        return count(Int(seconds.rounded()), "second")
    }
}

/// The month the end card offers next: one already started first, then one nobody has looked
/// at, newest first inside each, and only months with previews on this phone still to look at.
/// Read off the summaries the database gives, so it agrees with the month card and Home.
enum NextMonth {
    struct Pick: Sendable, Equatable {
        var month: MonthKey
        /// Previews on this phone still to look at: "211 left".
        var left: Int
    }

    static func pick(from summaries: [ScopeSummary], after current: MonthKey?) -> Pick? {
        let open = summaries
            .filter { $0.key != current && $0.unreviewedLocalCount > 0 }
            .sorted { $0.key > $1.key }
        let started = open.first { $0.reviewedCount > 0 }
        guard let chosen = started ?? open.first else { return nil }
        return Pick(month: chosen.key, left: chosen.unreviewedLocalCount)
    }
}

/// Where the changes stand, in calm words: what waits, for what, and that it goes on its own.
/// Never a warning colour and never a button that cannot work right now.
struct PushLine: Sendable, Equatable {
    var title: String
    var detail: String?
    /// Online with changes waiting: a push could start right now, so the card offers it.
    var offersPush = false

    static func make(pending: Int, pushing: Bool, network: NetworkStatus) -> PushLine {
        let changes = count(pending, "change")
        if pushing {
            return PushLine(title: "Pushing \(changes).", detail: "A push that is cut short is tried again.")
        }
        guard pending > 0 else {
            return PushLine(title: "All on Immich.", detail: nil)
        }
        if !network.online || network.serverUnreachable {
            let one = pending == 1
            let what = network.online ? "your server" : "the network"
            return PushLine(
                title: "\(changes) \(one ? "waits" : "wait") for \(what). \(one ? "It goes" : "They go") on \(one ? "its" : "their") own.",
                detail: "Saved on this phone. Leaving the app does not lose \(one ? "it" : "them")."
            )
        }
        return PushLine(
            title: "\(changes) to push.",
            detail: pending == 1
                ? "It also goes on its own when you close the viewer."
                : "They also go on their own when you close the viewer.",
            offersPush: true
        )
    }
}

/// The catch-up card: the Session has reached the last photo of a month that is still coming
/// down. Says what is here, that the rest comes on its own, and whether anything more will
/// arrive while you wait.
struct ArrivalLine: Sendable, Equatable {
    /// "You are at the last photo that has arrived: 88 of 288."
    var position: String
    /// What the rest is doing.
    var title: String
    /// What happens to this card.
    var next: String
    /// Nothing comes down until something changes, so the card offers another month first.
    var waiting: Bool

    /// Why a download is not moving, when it is not.
    enum Hold: Sendable, Equatable {
        case none
        case network
        case server
        case wifi
        case paused
    }

    /// The network's part is `ResumePolicy.wait`, the same words the month panel and the ribbon
    /// use, so the card and Home never disagree about what a download waits for.
    static func hold(downloading: Bool, network: NetworkStatus, wifiOnly: Bool) -> Hold {
        switch ResumePolicy.wait(network: network, wifiOnly: wifiOnly) {
        case .network: return .network
        case .server: return .server
        case .wifi: return .wifi
        case nil: return downloading ? .none : .paused
        }
    }

    static func make(month: String, here: Int, total: Int, hold: Hold) -> ArrivalLine {
        let other = max(total - here, 0)
        let position = "You are at the last photo that has arrived: \(here) of \(total)."
        switch hold {
        case .none:
            return ArrivalLine(
                position: position,
                title: "The other \(other) are on their way and continue in the background.",
                next: "They appear here as they land, and this card steps aside.",
                waiting: false
            )
        case .network, .server, .wifi:
            let reason = hold == .network ? "Waiting for network" : hold == .server ? "Waiting for your server" : "Waiting for Wi-Fi"
            return ArrivalLine(
                position: position,
                title: "\(reason). The other \(other) come down on their own.",
                next: "Nothing more to cull until \(month) arrives.",
                waiting: true
            )
        case .paused:
            return ArrivalLine(
                position: position,
                title: "The download of \(month) is paused. The other \(other) come down when it goes on.",
                next: "Nothing more to cull until \(month) arrives.",
                waiting: true
            )
        }
    }
}

private func count(_ n: Int, _ noun: String) -> String {
    "\(n) \(noun)\(n == 1 ? "" : "s")"
}
