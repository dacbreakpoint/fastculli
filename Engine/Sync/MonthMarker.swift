import Foundation
import GRDB

/// "Mark as done": a month culled somewhere else, in the Immich web app say, that this phone
/// has never looked at. Immich's favourites are taken as they stand. Every photo nobody has
/// looked at here gets a reviewed mark, which makes the month Done, and no Verdict is written,
/// so a Push has nothing to send and nothing on the server changes. Previews still queued for
/// the month are dropped from the queue; the ones already here stay until a tidy up removes
/// them.
///
/// "Reopen month" takes back exactly the marks this wrote, recognised by the Scope's
/// `markedDoneAt` stamp. Photos looked at in the viewer keep theirs, and so does every Verdict.
struct MonthMarker: Sendable {
    let database: AppDatabase
    let dateSource: DateSource

    struct Result: Sendable, Equatable {
        /// Photos that got a reviewed mark (or lost one, when reopening).
        var marked: Int
        /// Queued previews that will not come down after all.
        var dequeued: Int = 0
    }

    /// The month needs a Scope and its Assets: pick it and walk it first.
    @discardableResult
    func markDone(_ month: MonthKey) async throws -> Result {
        let now = dateSource.now()
        return try await database.writer.write { db in
            guard var scope = try Scope.fetchOne(db, key: month.string) else { return Result(marked: 0) }
            try db.execute(
                sql: """
                    UPDATE asset SET reviewedAt = ?
                    WHERE scopeMonth = ? AND reviewedAt IS NULL AND missingSince IS NULL
                    """,
                arguments: [now, month.string]
            )
            let marked = db.changesCount
            // Discarded rather than deleted: "Download again" brings them back like any other.
            try db.execute(
                sql: """
                    UPDATE localCopy SET state = 'discarded', failed = 0, attempts = 0, updatedAt = ?
                    WHERE state IN ('queued', 'downloading')
                    AND assetId IN (SELECT id FROM asset WHERE scopeMonth = ?)
                    """,
                arguments: [now, month.string]
            )
            let dequeued = db.changesCount
            scope.markedDoneAt = now
            try scope.update(db)
            return Result(marked: marked, dequeued: dequeued)
        }
    }

    /// Undo "Mark as done": the marks it wrote go, the ones the viewer wrote stay.
    @discardableResult
    func reopen(_ month: MonthKey) async throws -> Result {
        try await database.writer.write { db in
            guard var scope = try Scope.fetchOne(db, key: month.string), let stamp = scope.markedDoneAt else {
                return Result(marked: 0)
            }
            try db.execute(
                sql: """
                    UPDATE asset SET reviewedAt = NULL
                    WHERE scopeMonth = ? AND reviewedAt = ?
                    AND id NOT IN (SELECT assetId FROM verdict)
                    """,
                arguments: [month.string, stamp]
            )
            let cleared = db.changesCount
            scope.markedDoneAt = nil
            try scope.update(db)
            return Result(marked: cleared)
        }
    }
}
