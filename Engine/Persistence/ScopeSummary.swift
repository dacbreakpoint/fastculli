import Foundation
import GRDB

/// Everything the Sync page, the Grid headers and the Storage screen need about one month, in
/// one query. Derived, never stored.
struct ScopeSummary: Sendable, Equatable, Identifiable, FetchableRecord, Decodable {
    var month: String
    var serverCount: Int?
    var cursorIndex: Int
    var lastSyncAt: Date?
    /// When the month's photo list was last walked; nil for a month picked and never walked,
    /// which is a download that has not started yet.
    var enumeratedAt: Date?
    /// "Mark as done" was used on this month and not taken back.
    var markedDoneAt: Date?
    /// A removal of the previews that waits for a push. See `Scope`.
    var discardRequestedAt: Date?
    /// A removal of the previews under way, or cut short by the app dying.
    var discardingSince: Date?
    /// A download asked for while the network said no. See `Scope`.
    var downloadAskedAt: Date?
    var assetCount: Int
    /// The assets of the month that can still be looked at: `assetCount` without the ones the
    /// server no longer has. A photo that is gone can never get a reviewed mark, so counting it
    /// would leave the month one short of done for ever.
    var reviewableCount: Int
    var localCount: Int
    /// Previews on this phone that still have to be looked at: the local copies of assets the
    /// server still has and nobody has reviewed. What is on the phone and what has been looked
    /// at drift apart once a month is tidied away and a new photo arrives, so the panel counts
    /// the work in front of the user from this rather than from `reviewedCount`.
    var unreviewedLocalCount: Int
    var queuedCount: Int
    var failedCount: Int
    var reviewedCount: Int
    var favouriteCount: Int
    var pendingCount: Int
    var conflictCount: Int
    var missingCount: Int
    var bytes: Int
    /// The newest `reviewedAt` in the month: when it was culled. nil when nothing was looked at.
    var lastReviewedAt: Date?

    var id: String { month }
    var key: MonthKey { MonthKey(month) ?? MonthKey(year: 1970, month: 1) }

    /// The count to estimate from: what the server said, or what we already know about.
    var countForEstimate: Int { serverCount ?? assetCount }

    var isFullyLocal: Bool { reviewableCount > 0 && localCount >= reviewableCount }

    /// Unreviewed, still-on-server photos that are not on this phone (queued, failed, or never
    /// downloaded). Reviewed photos whose previews were tidied away are excluded so a tidied
    /// month with one newly arrived preview is not mistaken for a half-downloaded month.
    var missingUnreviewedCount: Int {
        max(0, reviewableCount - reviewedCount - unreviewedLocalCount)
    }

    /// Some previews are here, while other previews of the month are still queued, failed, or
    /// missing from this device.
    var isPartiallyLocal: Bool {
        localCount > 0 && (queuedCount > 0 || failedCount > 0 || missingUnreviewedCount > 0)
    }

    /// Every photo of the month that is still on the server has been looked at.
    var isFullyLookedAt: Bool { reviewableCount > 0 && reviewedCount >= reviewableCount }

    /// Looked at to the end and every Verdict is on Immich: the month can go.
    var isDone: Bool { isFullyLookedAt && pendingCount == 0 }

    /// Done and the previews are gone; the hearts and the log stay.
    var isGone: Bool { isDone && localCount == 0 }

    /// Previews still to come down. What the Scope used to store as `syncing`.
    var isDownloading: Bool { queuedCount > 0 }

    /// "Remove previews" was asked for and holds until the month's decisions are on Immich.
    var removalWaitsForPush: Bool { discardRequestedAt != nil && pendingCount > 0 }

    /// Picked and never walked: the download was asked for while it could not start (offline,
    /// the server away, or Pause before the walk), so it waits for the next way to the server.
    var waitsToStart: Bool { enumeratedAt == nil && localCount == 0 && assetCount == 0 }

    /// The previews are being removed right now, or were when the app died.
    var isRemoving: Bool { discardingSince != nil }

    static let query = """
        SELECT
            s.month AS month,
            s.serverCount AS serverCount,
            s.cursorIndex AS cursorIndex,
            s.lastSyncAt AS lastSyncAt,
            s.enumeratedAt AS enumeratedAt,
            s.markedDoneAt AS markedDoneAt,
            s.discardRequestedAt AS discardRequestedAt,
            s.discardingSince AS discardingSince,
            s.downloadAskedAt AS downloadAskedAt,
            (SELECT COUNT(*) FROM asset a WHERE a.scopeMonth = s.month) AS assetCount,
            (SELECT COUNT(*) FROM asset a
                WHERE a.scopeMonth = s.month AND a.missingSince IS NULL) AS reviewableCount,
            (SELECT COUNT(*) FROM asset a JOIN localCopy c ON c.assetId = a.id
                WHERE a.scopeMonth = s.month AND c.state = 'local') AS localCount,
            (SELECT COUNT(*) FROM asset a JOIN localCopy c ON c.assetId = a.id
                WHERE a.scopeMonth = s.month AND c.state = 'local'
                AND a.missingSince IS NULL AND a.reviewedAt IS NULL) AS unreviewedLocalCount,
            (SELECT COUNT(*) FROM asset a JOIN localCopy c ON c.assetId = a.id
                WHERE a.scopeMonth = s.month AND c.state IN ('queued', 'downloading')
                AND c.failed = 0 AND a.missingSince IS NULL) AS queuedCount,
            (SELECT COUNT(*) FROM asset a JOIN localCopy c ON c.assetId = a.id
                WHERE a.scopeMonth = s.month AND c.failed = 1
                AND a.missingSince IS NULL) AS failedCount,
            (SELECT COUNT(*) FROM asset a
                WHERE a.scopeMonth = s.month AND a.reviewedAt IS NOT NULL
                AND a.missingSince IS NULL) AS reviewedCount,
            (SELECT COUNT(*) FROM asset a LEFT JOIN verdict v ON v.assetId = a.id
                WHERE a.scopeMonth = s.month
                AND (CASE WHEN v.value IS NULL THEN a.serverFavorite ELSE (v.value = 'favourite') END)) AS favouriteCount,
            (SELECT COUNT(*) FROM asset a JOIN verdict v ON v.assetId = a.id
                WHERE a.scopeMonth = s.month AND v.push = 'pending') AS pendingCount,
            (SELECT COUNT(*) FROM asset a JOIN verdict v ON v.assetId = a.id
                WHERE a.scopeMonth = s.month AND v.push = 'conflict') AS conflictCount,
            (SELECT COUNT(*) FROM asset a WHERE a.scopeMonth = s.month AND a.missingSince IS NOT NULL) AS missingCount,
            (SELECT COALESCE(SUM(COALESCE(c.previewBytes, 0) + COALESCE(c.thumbnailBytes, 0)), 0)
                FROM asset a JOIN localCopy c ON c.assetId = a.id
                WHERE a.scopeMonth = s.month AND c.state = 'local') AS bytes,
            (SELECT MAX(a.reviewedAt) FROM asset a WHERE a.scopeMonth = s.month) AS lastReviewedAt
        FROM scope s
        ORDER BY s.month DESC
        """
}

extension Repository {
    func scopeSummaries() async throws -> [ScopeSummary] {
        try await database.writer.read { db in
            try ScopeSummary.fetchAll(db, sql: ScopeSummary.query)
        }
    }

    func sizeSamples() async throws -> SizeSamples {
        try await database.writer.read { db in
            try SizeSamples.fetchOne(db, key: SizeSamples.singletonId)
                ?? SizeSamples(id: 1, previewCount: 0, previewBytes: 0, thumbnailCount: 0, thumbnailBytes: 0)
        }
    }
}
