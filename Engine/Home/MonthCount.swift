import Foundation
import GRDB

/// How many photos the server holds for a month, so the ribbon can draw every month back to
/// the first photo to scale. A cache, refilled at most once a day; never a download.
struct MonthCount: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "monthCount"

    var month: String
    var serverCount: Int
    /// How many of them Immich holds as favourites; 0 when the server could not say.
    var favouriteCount: Int
    var countedAt: Date

    var key: MonthKey { MonthKey(month) ?? MonthKey(year: 1970, month: 1) }

    init(month: MonthKey, serverCount: Int, favouriteCount: Int = 0, countedAt: Date) {
        self.month = month.string
        self.serverCount = serverCount
        self.favouriteCount = favouriteCount
        self.countedAt = countedAt
    }
}

extension Repository {
    func monthCounts() async throws -> [MonthCount] {
        try await database.writer.read { db in
            try MonthCount.order(Column("month").desc).fetchAll(db)
        }
    }

    func monthCount(_ month: MonthKey) async throws -> MonthCount? {
        try await database.writer.read { db in try MonthCount.fetchOne(db, key: month.string) }
    }

    func saveMonthCount(_ count: MonthCount) async throws {
        try await database.writer.write { db in try count.save(db) }
    }

    /// One transaction for a whole library's worth of rows.
    func saveMonthCounts(_ counts: [MonthCount]) async throws {
        try await database.writer.write { db in
            for count in counts { try count.save(db) }
        }
    }
}
