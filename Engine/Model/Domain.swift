import Foundation
import GRDB

// MARK: - Enumerations

/// The lifecycle of a LocalCopy. `failed` is not a state: it is a retry-counted substate of
/// `queued`, carried by `LocalCopy.failed` + `attempts`.
enum CopyState: String, Codable, Sendable, CaseIterable {
    case absent, queued, downloading, local, discarded
}

enum VerdictValue: String, Codable, Sendable {
    case favourite, notFavourite

    var isFavourite: Bool { self == .favourite }
}

enum PushState: String, Codable, Sendable {
    case pending, pushed, conflict
}

enum SyncRunKind: String, Codable, Sendable {
    case enumerate, download, push, recheck, discard
}

enum SyncOutcome: String, Codable, Sendable {
    case running, succeeded, failed, paused, cancelled, blocked
}

enum LogLevel: String, Codable, Sendable {
    case info, ok, warn, bad
}

// MARK: - Records

/// One picked month: the unit the app downloads, culls and discards. A download intent only; it
/// owns nothing on the server.
///
/// Whether a month is downloading, on the phone or gone is read off its LocalCopies, every time
/// (`ScopeSummary`). The Scope keeps only the two facts nothing else can tell: a removal the user
/// asked for that waits for a push, and a removal that was under way.
struct Scope: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "scope"

    var month: String
    /// Result of `search/statistics` for the month; nil until counted.
    var serverCount: Int?
    var enumeratedAt: Date?
    var lastSyncAt: Date?
    /// Viewer cursor, persisted per Scope.
    var cursorIndex: Int
    var createdAt: Date
    /// Set by "Mark as done", cleared by "Reopen month". See `MonthMarker`.
    var markedDoneAt: Date?
    /// "Remove previews" was asked for while the month still held decisions to push. The
    /// removal finishes itself after the next successful push; downloading the month again
    /// takes the request back. See `DiscardEngine`.
    var discardRequestedAt: Date?
    /// Set while the previews are being deleted, cleared once the copies say so. Still set at
    /// launch means the app died half way, and the removal runs again.
    var discardingSince: Date?
    /// A download asked for while there was no way to the server ("Download 640 photos when
    /// online"). Tells the user's ask apart from "keep this month fresh" picking the month.
    var downloadAskedAt: Date?

    var key: MonthKey { MonthKey(month) ?? MonthKey(year: 1970, month: 1) }

    init(month: MonthKey, createdAt: Date) {
        self.month = month.string
        self.serverCount = nil
        self.enumeratedAt = nil
        self.lastSyncAt = nil
        self.cursorIndex = 0
        self.createdAt = createdAt
        self.markedDoneAt = nil
        self.discardRequestedAt = nil
        self.discardingSince = nil
        self.downloadAskedAt = nil
    }
}

/// The server-side photo record as we know it. Cached metadata, always re-fetchable.
struct Asset: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "asset"

    var id: String
    var scopeMonth: String
    var fileCreatedAt: Date
    var localDateTime: Date
    var width: Int
    var height: Int
    var thumbhash: String?
    var checksum: String?
    /// The server's favourite flag as last read.
    var serverFavorite: Bool
    /// Snapshot of the server flag taken when the preview was downloaded. nil until then.
    var favoriteAtSync: Bool?
    var updatedAt: Date
    /// Set when the Asset stopped appearing in an enumeration. Marked, never deleted locally.
    var missingSince: Date?
    /// Set when the Asset was passed in the culling viewer.
    var reviewedAt: Date?
    /// Optional device upload identifier (for Immich iOS, `PHAsset.localIdentifier`).
    var deviceAssetId: String? = nil

    var aspectRatio: Double {
        height > 0 ? Double(width) / Double(height) : 1
    }
}

/// The on-device Preview + thumbnail files for one Asset, plus their download state.
struct LocalCopy: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "localCopy"

    var assetId: String
    var state: CopyState
    /// Retry counter for the `failed` substate of `queued`.
    var attempts: Int
    /// True once `attempts` reached the retry limit: still `queued`, but out of the live queue.
    var failed: Bool
    var previewBytes: Int?
    var thumbnailBytes: Int?
    var lastError: String?
    var updatedAt: Date

    /// Downloadable right now: queued and not parked as failed.
    var isReady: Bool { state == .queued && !failed }

    var totalBytes: Int { (previewBytes ?? 0) + (thumbnailBytes ?? 0) }
}

/// The user's decision on one Asset.
struct Verdict: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "verdict"

    var assetId: String
    var value: VerdictValue
    var decidedAt: Date
    var push: PushState
}

/// One execution of enumerate, download, push, recheck or discard.
struct SyncRun: Codable, Sendable, Hashable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "syncRun"

    var id: Int64?
    var kind: SyncRunKind
    var startedAt: Date
    var finishedAt: Date?
    var queued: Int
    var done: Int
    var failed: Int
    var bytes: Int
    var outcome: SyncOutcome
    var detail: String?

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    init(kind: SyncRunKind, startedAt: Date) {
        self.id = nil
        self.kind = kind
        self.startedAt = startedAt
        self.finishedAt = nil
        self.queued = 0
        self.done = 0
        self.failed = 0
        self.bytes = 0
        self.outcome = .running
        self.detail = nil
    }
}

/// A timestamped line attached to a SyncRun or to the app. Never one per file.
struct LogEntry: Codable, Sendable, Hashable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "logEntry"

    var id: Int64?
    var at: Date
    var level: LogLevel
    var message: String
    var assetId: String?
    var runId: Int64?
    /// The one line that sums a SyncRun up. The Log is never one line per file.
    var summary: Bool

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    init(
        at: Date,
        level: LogLevel,
        message: String,
        assetId: String? = nil,
        runId: Int64? = nil,
        summary: Bool = false
    ) {
        self.id = nil
        self.at = at
        self.level = level
        self.message = message
        self.assetId = assetId
        self.runId = runId
        self.summary = summary
    }
}

/// Running totals that turn the default per-photo constant into a measured one.
struct SizeSamples: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "sizeSamples"

    var id: Int
    var previewCount: Int
    var previewBytes: Int
    var thumbnailCount: Int
    var thumbnailBytes: Int

    static let singletonId = 1

    var measuredPreviewBytes: Int? {
        previewCount > 0 ? previewBytes / previewCount : nil
    }

    var measuredThumbnailBytes: Int? {
        thumbnailCount > 0 ? thumbnailBytes / thumbnailCount : nil
    }
}
