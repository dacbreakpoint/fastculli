import Foundation

/// The network's mood in one word, for the chip at the top of Home. Home says it once, here, and
/// never in red or orange: a network that is away loses nothing, it only makes things wait.
enum Connection: Equatable {
    /// Online and the server answers. `at` is when the server last finished a run for us.
    case synced(at: Date?)
    /// Changes are on their way to Immich right now.
    case pushing
    /// Online, the first look at the server is under way and nothing has finished to date the
    /// chip by yet.
    case syncing
    /// Online, probing the server before its first answer.
    case connecting
    /// Online, probing the server and waiting past the slow-connection threshold with no answer.
    case slowConnecting
    /// Online, but the way to the server dropped twice in the last few minutes.
    case patchy
    case offline
    /// A network, but the server does not answer: behind a VPN, on the home network, switched off.
    case serverAway
    /// Cellular while previews go over Wi-Fi only. Changes still push; previews wait.
    case wifiOnly

    init(status: NetworkStatus, wifiOnly: Bool, pushing: Bool, syncing: Bool = false, lastSyncedAt: Date?) {
        if !status.online {
            self = .offline
        } else if status.serverUnreachable {
            self = .serverAway
        } else if status.slowConnecting {
            self = .slowConnecting
        } else if status.server == .unknown, status.checkingServer {
            self = .connecting
        } else if pushing {
            self = .pushing
        } else if status.patchy {
            self = .patchy
        } else if wifiOnly, status.expensive {
            self = .wifiOnly
        } else if syncing, lastSyncedAt == nil {
            self = .syncing
        } else {
            self = .synced(at: lastSyncedAt)
        }
    }

    /// "Synced 08:40", "Connecting…", "Slow connection…", "Offline", "Patchy network", "Server away", "Wi-Fi only".
    func title(now: Date, calendar: Calendar = .current) -> String {
        switch self {
        case .synced(let at):
            guard let at else { return "Online" }
            return calendar.isDate(at, inSameDayAs: now)
                ? "Synced \(ClockText.time(at))"
                : "Synced \(MonthText.day(at))"
        case .pushing: return "Pushing…"
        case .syncing: return "Syncing…"
        case .connecting: return "Connecting…"
        case .slowConnecting: return "Slow connection…"
        case .patchy: return "Patchy network"
        case .offline: return "Offline"
        case .serverAway: return "Server away"
        case .wifiOnly: return "Wi-Fi only"
        }
    }

    /// The SF Symbol in front of the word: a cloud for the network, a server for the server.
    var symbol: String {
        switch self {
        case .synced: return "checkmark.icloud"
        case .syncing, .connecting: return "arrow.triangle.2.circlepath.icloud"
        case .slowConnecting: return "clock"
        case .pushing: return "icloud.and.arrow.up"
        case .patchy: return "cloud.drizzle"
        case .offline: return "icloud.slash"
        case .serverAway: return "server.rack"
        case .wifiOnly: return "wifi"
        }
    }

    /// The sheet's heading: "You are offline", "Your server is away", "Connection is slow".
    var heading: String {
        switch self {
        case .synced, .pushing, .syncing: return "All synced"
        case .connecting: return "Connecting to Immich"
        case .slowConnecting: return "Connection is slow"
        case .patchy: return "The network is patchy"
        case .offline: return "You are offline"
        case .serverAway: return "Your server is away"
        case .wifiOnly: return "On cellular, Wi-Fi only"
        }
    }

    /// Under the heading, one or two sentences. `host` is the server's name when there is one.
    func lead(host: String?, usesVPN: Bool = false) -> String {
        let target = host ?? "Your server"
        switch self {
        case .synced, .pushing, .syncing:
            return "Immich has everything you decided, or gets it in a moment."
        case .connecting:
            return "Checking whether \(host ?? "your server") is reachable."
        case .slowConnecting:
            if usesVPN {
                return "\(target) is taking longer than usual to answer. Your VPN is active — FastCulli will finish connecting as soon as it responds."
            }
            return "\(target) has not answered yet — no VPN is active. If your domain routes through Tailscale or a home VPN, turn it on and FastCulli will connect automatically."
        case .patchy:
            return "Everything keeps going and picks up where it stopped."
        case .offline:
            return "Nothing is lost. Here is what this phone holds and what waits."
        case .serverAway:
            if usesVPN {
                return "\(target) does not answer, even though a VPN is active. Check that your server is running and reachable on your tunnel."
            }
            if ImmichClient.isPrivateOrTailscaleHost(host) {
                return "\(target) timed out — no VPN is active. Turn on Tailscale or your home VPN and FastCulli will reconnect automatically."
            }
            return "\(target) timed out — no VPN is active. If your domain routes through Tailscale or a VPN, turn it on and FastCulli will reconnect automatically."
        case .wifiOnly:
            return "Previews wait for Wi-Fi. Your changes are tiny and go out now."
        }
    }

    /// Changes cannot leave the phone right now; they wait and go on their own.
    var holdsChanges: Bool {
        self == .offline || self == .serverAway
    }
}

/// When something happened, as Home says it: "today at 08:14", "yesterday at 21:02",
/// "on 9 Oct at 08:14". Wall-clock time, 24 hours, as the rest of the app writes it.
enum ClockText {
    /// "08:14"
    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    static func when(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "today at \(time(date))" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday at \(time(date))"
        }
        return "on \(MonthText.day(date)) at \(time(date))"
    }
}

/// The strip that appears only while changes wait: what waits, that it goes on its own, and when
/// Immich last heard from us. Ink on a tint, never a warning colour.
struct QueueLine: Equatable {
    /// Drawn in semibold: "12 changes wait for the network."
    var lead: String
    /// The rest of the first sentence in regular weight: "They go on their own."
    var rest: String?
    /// The smaller line under it.
    var detail: String?
    var symbol: String
    /// The server is away: the strip offers to ask it again.
    var offersTryAgain = false

    /// nil when nothing waits, or when the changes go out on their own without a word.
    static func make(
        connection: Connection,
        pending: Int,
        lastPushedAt: Date?,
        now: Date,
        host: String?,
        device: String,
        usesVPN: Bool = false,
        calendar: Calendar = .current
    ) -> QueueLine? {
        guard pending > 0 else { return nil }
        let changes = Plural.changes(pending)
        let last = lastPushedAt.map { "Last on Immich \(ClockText.when($0, now: now, calendar: calendar))." }
        switch connection {
        case .pushing:
            return QueueLine(lead: "Pushing \(changes) to Immich…", symbol: "arrow.up.circle")
        case .offline:
            let saved = "Everything you hearted is saved on this \(device)."
            return QueueLine(
                lead: "\(changes) wait for the network.",
                rest: "They go on their own.",
                detail: [last, saved].compactMap { $0 }.joined(separator: " "),
                symbol: "arrow.up.circle"
            )
        case .slowConnecting:
            let hint = usesVPN
                ? "\(host ?? "Your server") is taking longer than usual. FastCulli will push automatically once it answers."
                : "No VPN is active. If \(host ?? "your server") routes through Tailscale or a VPN, turn it on and FastCulli will connect automatically."
            return QueueLine(
                lead: "\(changes) wait on a slow connection.",
                rest: "Everything is saved on this \(device).",
                detail: hint,
                symbol: "clock"
            )
        case .patchy:
            return QueueLine(
                lead: "\(changes) go out as the signal allows.",
                detail: ["A push that is cut short is tried again.", last].compactMap { $0 }.joined(separator: " "),
                symbol: "arrow.up.circle"
            )
        case .serverAway:
            let hint: String
            if usesVPN {
                hint = "\(host ?? "Your server") does not answer (VPN is active). Check that the server is running."
            } else if ImmichClient.isPrivateOrTailscaleHost(host) {
                hint = "\(host ?? "Your server") does not answer. Check Tailscale or your home VPN — FastCulli retries automatically."
            } else {
                hint = "\(host ?? "Your server") does not answer — no VPN is active. If it routes through Tailscale or a VPN, turn it on."
            }
            return QueueLine(
                lead: "\(changes) wait for your server.",
                rest: "They go on their own when it answers.",
                detail: hint,
                symbol: "server.rack",
                offersTryAgain: true
            )
        case .synced, .syncing, .connecting, .wifiOnly:
            // Online, the push goes on its own (on cellular too: a heart is a few bytes), and
            // the chip says when it went.
            return nil
        }
    }
}
