import GRDB
import XCTest
@testable import FastCulli

/// A database written by a build that still kept a state per Scope opens in this one with the
/// two facts that state carried, and nothing else.
final class ScopeMigrationTests: XCTestCase {

    func testOldScopeStatesBecomeTheTwoFactsThatMattered() throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue, upTo: "v4")
        try queue.write { db in
            for (month, state) in [
                ("2026-09", "syncing"), ("2026-08", "blocked"), ("2026-07", "discarding"),
                ("2026-06", "local"), ("2026-05", "selected"), ("2026-04", "stale"),
            ] {
                try db.execute(
                    sql: "INSERT INTO scope (month, state, cursorIndex, createdAt) VALUES (?, ?, 3, ?)",
                    arguments: [month, state, Date(timeIntervalSince1970: 1_780_000_000)]
                )
            }
        }

        let database = try AppDatabase(writer: queue)

        let scopes = try database.writer.read { db in
            try Scope.fetchAll(db).reduce(into: [String: Scope]()) { $0[$1.month] = $1 }
        }
        XCTAssertEqual(scopes.count, 6, "every picked month survives")
        XCTAssertNotNil(scopes["2026-08"]?.discardRequestedAt, "blocked: a removal waiting for a push")
        XCTAssertNil(scopes["2026-08"]?.discardingSince)
        XCTAssertNotNil(scopes["2026-07"]?.discardingSince, "discarding: a removal to finish at launch")
        XCTAssertNil(scopes["2026-07"]?.discardRequestedAt)
        for month in ["2026-09", "2026-06", "2026-05", "2026-04"] {
            XCTAssertNil(scopes[month]?.discardRequestedAt, month)
            XCTAssertNil(scopes[month]?.discardingSince, month)
        }
        XCTAssertEqual(scopes["2026-09"]?.cursorIndex, 3, "the rest of the row is kept as it was")

        let columns = try database.writer.read { db in try db.columns(in: "scope").map(\.name) }
        XCTAssertFalse(columns.contains("state"))
    }
}
