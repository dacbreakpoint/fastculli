import Foundation
import GRDB

/// Picking a month is the only way a month becomes something the app downloads. The planner
/// writes the Scope and nothing else: it never narrows, never discards and never deletes a file.
/// Letting go is always the user's word (a discard) or the tidy-up after a push.
struct MonthPlanner: Sendable {
    let database: AppDatabase
    let dateSource: DateSource

    /// Insert a Scope for every picked month that has none. Returns the months that were added,
    /// in the order they were asked for; a month that already had a Scope is left exactly as it is.
    @discardableResult
    func pick(_ months: [MonthKey]) async throws -> [MonthKey] {
        guard !months.isEmpty else { return [] }
        let now = dateSource.now()
        return try await database.writer.write { db in
            let existing = Set(try Scope.fetchAll(db).map(\.month))
            var added: [MonthKey] = []
            var seen = Set<String>()
            for month in months where !existing.contains(month.string) && seen.insert(month.string).inserted {
                try Scope(month: month, createdAt: now).insert(db)
                added.append(month)
            }
            return added
        }
    }

    /// "Keep this month fresh": today's month is picked on its own, so new photos have somewhere
    /// to land. Returns whether the Scope had to be added.
    @discardableResult
    func ensureCurrentMonth(keepFresh: Bool) async throws -> Bool {
        guard keepFresh, let current = dateSource.recentMonths(1).first else { return false }
        return try await pick([current]).isEmpty == false
    }
}
