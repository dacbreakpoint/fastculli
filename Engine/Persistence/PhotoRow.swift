import Foundation
import GRDB

/// One photo as the Grid and the culling viewer need it: the Asset, its LocalCopy state and its
/// Verdict in a single row. Both screens read the same shape, so what the Grid shows and what the
/// viewer walks can never drift apart.
struct PhotoRow: Sendable, Equatable, Identifiable, Hashable, FetchableRecord, Decodable {
    var id: String
    var scopeMonth: String
    var fileCreatedAt: Date
    var localDateTime: Date
    var width: Int
    var height: Int
    var serverFavorite: Bool
    var favoriteAtSync: Bool?
    var reviewedAt: Date?
    var missingSince: Date?
    var copyState: CopyState?
    /// The copy failed its last attempt and waits for "Retry failed".
    var copyParked: Bool?
    var verdictValue: VerdictValue?
    var verdictPush: PushState?
    /// Where this photo lives. Defaults to `.immich` for rows decoded from the Immich SQLite tables.
    var source: PhotoSource = .immich
    /// Local mode only: marked for deletion in the review queue (never true for Immich).
    var flaggedForDeletion: Bool = false
    /// Optional known file size in bytes (populated in Local mode for deletion space estimates).
    var fileBytes: Int? = nil

    enum CodingKeys: String, CodingKey {
        case id, scopeMonth, fileCreatedAt, localDateTime, width, height
        case serverFavorite, favoriteAtSync, reviewedAt, missingSince
        case copyState, copyParked, verdictValue, verdictPush
        case source, flaggedForDeletion, fileBytes
    }

    init(
        id: String,
        scopeMonth: String,
        fileCreatedAt: Date,
        localDateTime: Date,
        width: Int,
        height: Int,
        serverFavorite: Bool,
        favoriteAtSync: Bool? = nil,
        reviewedAt: Date? = nil,
        missingSince: Date? = nil,
        copyState: CopyState? = nil,
        copyParked: Bool? = nil,
        verdictValue: VerdictValue? = nil,
        verdictPush: PushState? = nil,
        source: PhotoSource = .immich,
        flaggedForDeletion: Bool = false,
        fileBytes: Int? = nil
    ) {
        self.id = id
        self.scopeMonth = scopeMonth
        self.fileCreatedAt = fileCreatedAt
        self.localDateTime = localDateTime
        self.width = width
        self.height = height
        self.serverFavorite = serverFavorite
        self.favoriteAtSync = favoriteAtSync
        self.reviewedAt = reviewedAt
        self.missingSince = missingSince
        self.copyState = copyState
        self.copyParked = copyParked
        self.verdictValue = verdictValue
        self.verdictPush = verdictPush
        self.source = source
        self.flaggedForDeletion = flaggedForDeletion
        self.fileBytes = fileBytes
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        scopeMonth = try c.decode(String.self, forKey: .scopeMonth)
        fileCreatedAt = try c.decode(Date.self, forKey: .fileCreatedAt)
        localDateTime = try c.decode(Date.self, forKey: .localDateTime)
        width = try c.decode(Int.self, forKey: .width)
        height = try c.decode(Int.self, forKey: .height)
        serverFavorite = try c.decode(Bool.self, forKey: .serverFavorite)
        favoriteAtSync = try c.decodeIfPresent(Bool.self, forKey: .favoriteAtSync)
        reviewedAt = try c.decodeIfPresent(Date.self, forKey: .reviewedAt)
        missingSince = try c.decodeIfPresent(Date.self, forKey: .missingSince)
        copyState = try c.decodeIfPresent(CopyState.self, forKey: .copyState)
        copyParked = try c.decodeIfPresent(Bool.self, forKey: .copyParked)
        verdictValue = try c.decodeIfPresent(VerdictValue.self, forKey: .verdictValue)
        verdictPush = try c.decodeIfPresent(PushState.self, forKey: .verdictPush)
        source = try c.decodeIfPresent(PhotoSource.self, forKey: .source) ?? .immich
        flaggedForDeletion = try c.decodeIfPresent(Bool.self, forKey: .flaggedForDeletion) ?? false
        fileBytes = try c.decodeIfPresent(Int.self, forKey: .fileBytes)
    }

    var month: MonthKey { MonthKey(scopeMonth) ?? MonthKey(utcOf: fileCreatedAt) }
    var isLocal: Bool { source == .local || copyState == .local }
    /// Queued or coming down, and still able to arrive on its own: what `MonthArrivals` counts.
    var isOnItsWay: Bool {
        source == .immich && (copyState == .queued || copyState == .downloading) && copyParked != true && missingSince == nil
    }
    var isReviewed: Bool { reviewedAt != nil }

    /// The one rule the whole app agrees on: flagging for deletion clears favourite status;
    /// otherwise a Verdict wins, and falling back to the origin library's flag.
    var isFavourite: Bool {
        guard !flaggedForDeletion else { return false }
        return verdictValue.map { $0 == .favourite } ?? serverFavorite
    }

    /// A heart the user set that has not reached the server yet.
    var isPendingFavourite: Bool {
        verdictValue != nil && verdictPush == .pending
    }

    var isConflicted: Bool { verdictPush == .conflict }

    var aspectRatio: Double {
        height > 0 ? Double(width) / Double(height) : 1
    }

    /// Wall-clock day, used only for the Grid's day sub-headers.
    var localDay: Date {
        Calendar.utc.startOfDay(for: localDateTime)
    }

    static let selection = """
        SELECT
            a.id AS id,
            a.scopeMonth AS scopeMonth,
            a.fileCreatedAt AS fileCreatedAt,
            a.localDateTime AS localDateTime,
            a.width AS width,
            a.height AS height,
            a.serverFavorite AS serverFavorite,
            a.favoriteAtSync AS favoriteAtSync,
            a.reviewedAt AS reviewedAt,
            a.missingSince AS missingSince,
            c.state AS copyState,
            c.failed AS copyParked,
            v.value AS verdictValue,
            v.push AS verdictPush
        FROM asset a
        LEFT JOIN localCopy c ON c.assetId = a.id
        LEFT JOIN verdict v ON v.assetId = a.id
        """
}

extension Repository {
    /// Every photo of these months, oldest first inside each month — the order the viewer walks.
    func photos(in months: [MonthKey], localOnly: Bool = false) async throws -> [PhotoRow] {
        guard !months.isEmpty else { return [] }
        let localClause = localOnly ? "AND c.state = 'local'" : ""
        return try await database.writer.read { db in
            try PhotoRow.fetchAll(
                db,
                sql: """
                    \(PhotoRow.selection)
                    WHERE a.scopeMonth IN \(months.sqlPlaceholders) \(localClause)
                    ORDER BY a.scopeMonth DESC, a.fileCreatedAt ASC, a.id ASC
                    """,
                arguments: months.sqlArguments
            )
        }
    }

    /// Everything the server and the app disagreed about, newest decision first.
    func conflicts() async throws -> [PhotoRow] {
        try await database.writer.read { db in
            try PhotoRow.fetchAll(
                db,
                sql: "\(PhotoRow.selection) WHERE v.push = 'conflict' ORDER BY v.decidedAt DESC"
            )
        }
    }

    func pendingVerdictCount() async throws -> Int {
        try await database.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM verdict WHERE push = 'pending'") ?? 0
        }
    }

    func photo(id: String) async throws -> PhotoRow? {
        try await database.writer.read { db in
            try PhotoRow.fetchOne(db, sql: "\(PhotoRow.selection) WHERE a.id = ?", arguments: [id])
        }
    }
}
