import Foundation

/// Should the app go and look for new photos by itself right now?
///
/// Pulled out of the view model so the answer is a table rather than a pile of conditions inside a
/// `Task`. Every reason to say no is a case, so the Sync page can say which one it was instead of
/// looking like it did nothing.
enum AutoSyncPolicy {
    /// Launching twice in a row should not re-walk every month again.
    static let minimumInterval: TimeInterval = 15 * 60

    enum Decision: Sendable, Equatable {
        case run
        case turnedOff
        case notConfigured
        case busy
        case offline
        /// "Sync on Wi-Fi only" is on and this path costs money.
        case wouldUseCellular
        case tooSoon

        var runs: Bool { self == .run }
    }

    static func decide(
        enabled: Bool,
        configured: Bool,
        busy: Bool,
        online: Bool,
        expensivePath: Bool,
        wifiOnly: Bool,
        lastRunAt: Date?,
        now: Date,
        minimumInterval: TimeInterval = AutoSyncPolicy.minimumInterval
    ) -> Decision {
        guard enabled else { return .turnedOff }
        guard configured else { return .notConfigured }
        guard !busy else { return .busy }
        guard online else { return .offline }
        if wifiOnly, expensivePath { return .wouldUseCellular }
        if let lastRunAt, now.timeIntervalSince(lastRunAt) < minimumInterval { return .tooSoon }
        return .run
    }

    /// A month that has never been counted has to be walked in full; one that has only needs the
    /// changes since its last sync. Both end in the same download queue.
    enum Step: Sendable, Equatable {
        case enumerate(MonthKey)
        case recheck(MonthKey, since: Date)

        var month: MonthKey {
            switch self {
            case .enumerate(let month): return month
            case .recheck(let month, _): return month
            }
        }
    }

    static func steps(months: [MonthKey], lastSyncAt: [MonthKey: Date]) -> [Step] {
        months.map { month in
            lastSyncAt[month].map { Step.recheck(month, since: $0) } ?? .enumerate(month)
        }
    }

    /// The months an automatic look walks, newest first: the current month when it is kept
    /// fresh, plus every month whose previews are on this phone, so their new photos come down
    /// too. A month that is not here is nobody's business until it is picked.
    static func months(current: MonthKey, keepCurrentMonthFresh: Bool, local: [MonthKey]) -> [MonthKey] {
        var months: [MonthKey] = keepCurrentMonthFresh ? [current] : []
        for month in local.sorted(by: >) where !months.contains(month) {
            months.append(month)
        }
        return months
    }
}
