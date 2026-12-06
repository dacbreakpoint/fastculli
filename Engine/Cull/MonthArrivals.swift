import Foundation
import GRDB

/// How much of a month is on this phone and how much is still on its way, read off the
/// LocalCopies. A Session that walks a month while it downloads watches this to know when the
/// next photos have landed, and the Grid to swap a dashed square for its thumbnail.
struct MonthArrivals: Sendable, Equatable {
    /// Previews on this phone.
    var here: Int
    /// Previews queued or coming down right now, a failed one waiting for its next attempt
    /// included. One parked after its last attempt is not: it only comes down through "Retry
    /// failed", so counting it would keep a Session waiting at the end for ever.
    var onTheWay: Int

    static let none = MonthArrivals(here: 0, onTheWay: 0)

    /// What the month will hold once everything on the way has landed.
    var total: Int { here + onTheWay }
    var isArriving: Bool { onTheWay > 0 }

    static func fetch(_ db: Database, month: MonthKey) throws -> MonthArrivals {
        let row = try Row.fetchOne(
            db,
            sql: """
                SELECT
                    COALESCE(SUM(c.state = 'local'), 0) AS here,
                    COALESCE(SUM(c.state IN ('queued', 'downloading') AND c.failed = 0), 0) AS onTheWay
                FROM asset a JOIN localCopy c ON c.assetId = a.id
                WHERE a.scopeMonth = ? AND a.missingSince IS NULL
                """,
            arguments: [month.string]
        )
        return MonthArrivals(here: row?["here"] ?? 0, onTheWay: row?["onTheWay"] ?? 0)
    }
}

extension Repository {
    func arrivals(in month: MonthKey) async throws -> MonthArrivals {
        try await database.writer.read { db in try MonthArrivals.fetch(db, month: month) }
    }

    /// Every change to the month's arrivals, starting with how it stands now. Only the newest
    /// value is kept while a reader is busy, so a download landing ten previews a second does
    /// not queue up ten reloads of a screen.
    func watchArrivals(in month: MonthKey) -> AsyncValueObservation<MonthArrivals> {
        ValueObservation
            .tracking { db in try MonthArrivals.fetch(db, month: month) }
            .removeDuplicates()
            .values(in: database.writer, bufferingPolicy: .bufferingNewest(1))
    }
}
