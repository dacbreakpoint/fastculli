import Foundation

/// One month bucket (`yyyy-MM`) — the unit a Scope covers.
///
/// Month boundaries are **UTC instants**. An Asset belongs to the Scope of the UTC month of its
/// `fileCreatedAt`, which is exactly the range the enumeration filter asks the server for, so an
/// Asset can never land in two Scopes or in none. Day grouping in the Grid uses `localDateTime`
/// instead, which is wall-clock and is only ever used for display.
struct MonthKey: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    let year: Int
    let month: Int

    init(year: Int, month: Int) {
        let zeroBased = year * 12 + (month - 1)
        self.year = zeroBased / 12
        self.month = zeroBased % 12 + 1
    }

    init?(_ string: String) {
        let parts = string.split(separator: "-")
        guard parts.count == 2,
              parts[0].count == 4, parts[1].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]),
              (1...12).contains(m)
        else { return nil }
        self.year = y
        self.month = m
    }

    /// The month a UTC instant falls into.
    init(utcOf date: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month], from: date)
        self.year = parts.year!
        self.month = parts.month!
    }

    /// The month a date falls into in the given calendar — this is how "this month" is chosen.
    init(localOf date: Date, calendar: Calendar) {
        let parts = calendar.dateComponents([.year, .month], from: date)
        self.year = parts.year!
        self.month = parts.month!
    }

    var string: String { String(format: "%04d-%02d", year, month) }
    var description: String { string }

    func advanced(byMonths delta: Int) -> MonthKey {
        MonthKey(year: year, month: month + delta)
    }

    /// First instant of the month, UTC.
    var startUTC: Date {
        var parts = DateComponents()
        parts.year = year
        parts.month = month
        parts.day = 1
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: parts)!
    }

    /// First instant of the following month, UTC — the exclusive upper bound.
    var endUTC: Date { advanced(byMonths: 1).startUTC }

    static func < (lhs: MonthKey, rhs: MonthKey) -> Bool {
        (lhs.year, lhs.month) < (rhs.year, rhs.month)
    }

    /// The `count` most recent months ending with the month `now` falls into, newest first.
    static func recent(months count: Int, now: Date, calendar: Calendar = .current) -> [MonthKey] {
        guard count > 0 else { return [] }
        let current = MonthKey(localOf: now, calendar: calendar)
        return (0..<count).map { current.advanced(byMonths: -$0) }
    }
}
