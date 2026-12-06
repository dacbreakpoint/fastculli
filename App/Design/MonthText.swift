import Foundation

/// How a month is written on screen. Formatted in UTC because a MonthKey is a UTC bucket, and a
/// month name must not shift with the device's time zone.
enum MonthText {
    /// "September 2026"
    static func long(_ month: MonthKey) -> String {
        format(month, as: "LLLL yyyy")
    }

    /// "September"
    static func name(_ month: MonthKey) -> String {
        format(month, as: "LLLL")
    }

    /// "Sep"
    static func short(_ month: MonthKey) -> String {
        format(month, as: "LLL")
    }

    /// "Oct 2024" — the eyebrow's "since".
    static func shortWithYear(_ month: MonthKey) -> String {
        format(month, as: "LLL yyyy")
    }

    /// "14 Jul" — the day a month was culled. Wall-clock, because it is a moment, not a bucket.
    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM"
        return formatter.string(from: date)
    }

    private static func format(_ month: MonthKey, as template: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = .utc
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = template
        return formatter.string(from: month.startUTC)
    }
}

/// "just now", "2 min ago", "yesterday": how the Recent rows date themselves.
enum RelativeText {
    static func ago(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) h ago" }
        if seconds < 2 * 86_400 { return "yesterday" }
        if seconds < 7 * 86_400 {
            let formatter = DateFormatter()
            formatter.dateFormat = "EEE"
            return formatter.string(from: date)
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM"
        return formatter.string(from: date)
    }
}
