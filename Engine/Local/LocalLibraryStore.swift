import Foundation
import GRDB

// MARK: - GRDB Records

struct LocalScopeRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "localScope"

    var month: String
    var cursorIndex: Int
    var markedDoneAt: Date?
    var cursorAssetId: String? = nil
}

struct LocalPhotoStateRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "localPhotoState"

    var assetId: String
    var month: String
    var reviewedAt: Date?
    var verdictValue: VerdictValue?
    var verdictDecidedAt: Date?
    var flaggedForDeletion: Bool
    var flaggedAt: Date?
}

// MARK: - Month Summary

/// Everything Local Home, the Local Month Panel, and the ribbon need about one month in Apple Photos.
struct LocalMonthSummary: Sendable, Equatable, Identifiable {
    var month: MonthKey
    var photoCount: Int
    var reviewedCount: Int
    var favouriteCount: Int
    var pendingFavoriteCount: Int
    var flaggedForDeletionCount: Int
    var cursorIndex: Int
    var markedDoneAt: Date?
    var lastReviewedAt: Date?

    var id: String { month.string }
    var unreviewedCount: Int { max(0, photoCount - reviewedCount) }
    var isFullyLookedAt: Bool { photoCount > 0 && reviewedCount >= photoCount }
    var isDone: Bool { isFullyLookedAt && pendingFavoriteCount == 0 && flaggedForDeletionCount == 0 }

    /// Adapts this local month into `ScopeSummary` so `MonthRibbon` and `NextMonth` can be reused
    /// verbatim with zero duplication.
    func asScopeSummary() -> ScopeSummary {
        ScopeSummary(
            month: month.string,
            serverCount: photoCount,
            cursorIndex: cursorIndex,
            lastSyncAt: nil,
            enumeratedAt: Date.distantPast,
            markedDoneAt: markedDoneAt,
            discardRequestedAt: nil,
            discardingSince: nil,
            downloadAskedAt: nil,
            assetCount: photoCount,
            reviewableCount: photoCount,
            localCount: photoCount,
            unreviewedLocalCount: unreviewedCount,
            queuedCount: 0,
            failedCount: 0,
            reviewedCount: reviewedCount,
            favouriteCount: favouriteCount,
            pendingCount: pendingFavoriteCount,
            conflictCount: 0,
            missingCount: 0,
            bytes: 0,
            lastReviewedAt: lastReviewedAt
        )
    }
}

/// Snapshot of the user's on-device Apple Photos library joined with FastCulli's local culling state.
struct LocalLibrarySnapshot: Sendable, Equatable {
    var authorization: LocalAuthorizationStatus
    var months: [LocalMonthSummary]
    var totalPhotos: Int
    var totalHearts: Int
    var pendingFavoriteCount: Int
    var flaggedForDeletion: [PhotoRow]
    var flaggedForDeletionBytes: Int
    var screenshotCount: Int = 0
    /// Cached raw `LocalAssetMetadata` from the latest snapshot so Heart Sync can reuse it without
    /// re-enumerating every `PHAsset` in Apple Photos.
    var assets: [LocalAssetMetadata] = []

    static let empty = LocalLibrarySnapshot(
        authorization: .notDetermined,
        months: [],
        totalPhotos: 0,
        totalHearts: 0,
        pendingFavoriteCount: 0,
        flaggedForDeletion: [],
        flaggedForDeletionBytes: 0,
        screenshotCount: 0,
        assets: []
    )
}

/// Owns all reads and writes for Local iOS Photos mode: merges live `LocalPhotoLibrary` metadata
/// with GRDB `localPhotoState` & `localScope` tables, batches favourite updates into one
/// `PHPhotoLibrary.performChanges`, and stages/executes batched deletions.
struct LocalLibraryStore: Sendable {
    let database: AppDatabase
    let library: any LocalPhotoLibrary
    let dateSource: DateSource
    /// When true, photos already reviewed in Immich also count as looked at in Local mode
    /// (merged non-destructively at read time — instant, offline, and reversible).
    var includeImmichReviewed: @Sendable () -> Bool = { false }

    // MARK: - Reading

    func snapshot() async throws -> LocalLibrarySnapshot {
        let auth = library.authorizationStatus()
        guard auth.canReadPhotos else {
            return LocalLibrarySnapshot(
                authorization: auth,
                months: [],
                totalPhotos: 0,
                totalHearts: 0,
                pendingFavoriteCount: 0,
                flaggedForDeletion: [],
                flaggedForDeletionBytes: 0
            )
        }

        let assets = await library.fetchAllImages()
        let mergeImmichReviewed = includeImmichReviewed()
        let (states, scopes, immichLookup) = try await database.writer.read { db in
            let states = try LocalPhotoStateRecord.fetchAll(db)
            let scopes = try LocalScopeRecord.fetchAll(db)
            let lookup = mergeImmichReviewed ? try ImmichReviewedLookup.load(from: db) : nil
            return (states, scopes, lookup)
        }

        let stateById = Dictionary(states.map { ($0.assetId, $0) }, uniquingKeysWith: { first, _ in first })
        let scopeByMonth = Dictionary(scopes.map { ($0.month, $0) }, uniquingKeysWith: { first, _ in first })

        // Prune rows whose assets no longer exist in Apple Photos (deleted externally or after our batch delete).
        let liveIds = Set(assets.map(\.id))
        let staleIds = states.map(\.assetId).filter { !liveIds.contains($0) }
        if !staleIds.isEmpty {
            try? await database.writer.write { db in
                try LocalPhotoStateRecord.deleteAll(db, keys: staleIds)
            }
        }

        var rowsByMonth: [MonthKey: [PhotoRow]] = [:]
        var flagged: [PhotoRow] = []

        for asset in assets {
            let row = Self.makeRow(
                asset: asset,
                state: stateById[asset.id],
                immichReviewedAt: immichLookup?.reviewedAt(for: asset)
            )
            rowsByMonth[asset.month, default: []].append(row)
            if row.flaggedForDeletion {
                flagged.append(row)
            }
        }

        // Order deletion queue newest-flagged (or newest photo) first so recent mistakes are on top.
        flagged.sort {
            let lhsDate = stateById[$0.id]?.flaggedAt ?? $0.fileCreatedAt
            let rhsDate = stateById[$1.id]?.flaggedAt ?? $1.fileCreatedAt
            return (lhsDate, $0.id) > (rhsDate, $1.id)
        }

        let flaggedBytes = flagged.isEmpty ? 0 : await library.estimateBytes(for: flagged.map(\.id))

        let months: [LocalMonthSummary] = rowsByMonth.keys.sorted(by: >).map { month in
            let rows = rowsByMonth[month] ?? []
            let scope = scopeByMonth[month.string]
            let reviewed = rows.count(where: \.isReviewed)
            let favourites = rows.count(where: \.isFavourite)
            let pendingFavs = rows.count { row in
                guard !row.flaggedForDeletion, let verdict = row.verdictValue else { return false }
                return verdict.isFavourite != row.serverFavorite
            }
            let flaggedCount = rows.count(where: \.flaggedForDeletion)
            let lastReviewed = rows.compactMap(\.reviewedAt).max()
            return LocalMonthSummary(
                month: month,
                photoCount: rows.count,
                reviewedCount: reviewed,
                favouriteCount: favourites,
                pendingFavoriteCount: pendingFavs,
                flaggedForDeletionCount: flaggedCount,
                cursorIndex: scope?.cursorIndex ?? 0,
                markedDoneAt: scope?.markedDoneAt,
                lastReviewedAt: lastReviewed
            )
        }

        return LocalLibrarySnapshot(
            authorization: auth,
            months: months,
            totalPhotos: assets.count,
            totalHearts: months.reduce(0) { $0 + $1.favouriteCount },
            pendingFavoriteCount: months.reduce(0) { $0 + $1.pendingFavoriteCount },
            flaggedForDeletion: flagged,
            flaggedForDeletionBytes: flaggedBytes,
            screenshotCount: assets.count(where: \.isScreenshot),
            assets: assets
        )
    }

    /// Every screenshot in Apple Photos, newest first, joined with FastCulli's local culling state.
    func screenshots() async -> [PhotoRow] {
        let auth = library.authorizationStatus()
        guard auth.canReadPhotos else { return [] }
        let assets = await library.fetchAllImages().filter(\.isScreenshot)
        guard !assets.isEmpty else { return [] }
        let ids = assets.map(\.id)
        let mergeImmichReviewed = includeImmichReviewed()
        let (states, immichLookup): ([LocalPhotoStateRecord], ImmichReviewedLookup?) = (try? await database.writer.read { db -> ([LocalPhotoStateRecord], ImmichReviewedLookup?) in
            let states = try LocalPhotoStateRecord.fetchAll(db, keys: ids)
            let lookup = mergeImmichReviewed ? try ImmichReviewedLookup.load(from: db) : nil
            return (states, lookup)
        }) ?? ([], nil)
        let stateById = Dictionary(states.map { ($0.assetId, $0) }, uniquingKeysWith: { first, _ in first })
        return assets
            .sorted { ($0.creationDate, $0.id) > ($1.creationDate, $1.id) }
            .map { Self.makeRow(asset: $0, state: stateById[$0.id], immichReviewedAt: immichLookup?.reviewedAt(for: $0)) }
    }

    func photos(in month: MonthKey) async -> [PhotoRow] {
        let auth = library.authorizationStatus()
        guard auth.canReadPhotos else { return [] }
        let assets = await library.fetchAllImages().filter { $0.month == month }
        let mergeImmichReviewed = includeImmichReviewed()
        let (states, immichLookup): ([LocalPhotoStateRecord], ImmichReviewedLookup?) = (try? await database.writer.read { db -> ([LocalPhotoStateRecord], ImmichReviewedLookup?) in
            let states = try LocalPhotoStateRecord
                .filter(Column("month") == month.string)
                .fetchAll(db)
            let lookup = mergeImmichReviewed ? try ImmichReviewedLookup.load(from: db) : nil
            return (states, lookup)
        }) ?? ([], nil)
        let stateById = Dictionary(states.map { ($0.assetId, $0) }, uniquingKeysWith: { first, _ in first })
        return assets
            .sorted { ($0.creationDate, $0.id) < ($1.creationDate, $1.id) }
            .map { Self.makeRow(asset: $0, state: stateById[$0.id], immichReviewedAt: immichLookup?.reviewedAt(for: $0)) }
    }

    func savedCursor(for month: MonthKey) async -> SavedCursor {
        let record = try? await database.writer.read { db in
            try LocalScopeRecord.fetchOne(db, key: month.string)
        }
        guard let record else { return .none }
        return SavedCursor(photoId: record.cursorAssetId, index: record.cursorIndex)
    }

    func saveCursor(_ cursor: SavedCursor, for month: MonthKey) async {
        try? await database.writer.write { db in
            var record = try LocalScopeRecord.fetchOne(db, key: month.string)
                ?? LocalScopeRecord(month: month.string, cursorIndex: 0, markedDoneAt: nil)
            record.cursorIndex = max(0, cursor.index)
            record.cursorAssetId = cursor.photoId
            try record.save(db)
        }
    }

    // MARK: - Decisions (Verdicts & Deletion Flags)

    @discardableResult
    func recordDecision(_ decision: VerdictBook.Decision, for assetId: String) async throws -> VerdictBook.Entry {
        let now = dateSource.now()
        let monthString = await monthString(for: assetId)
        return try await database.writer.write { db in
            let existing = try LocalPhotoStateRecord.fetchOne(db, key: assetId)
            let beforeVerdict: Verdict? = existing?.verdictValue.map {
                Verdict(assetId: assetId, value: $0, decidedAt: existing?.verdictDecidedAt ?? now, push: .pending)
            }
            var record = existing ?? LocalPhotoStateRecord(
                assetId: assetId,
                month: monthString,
                reviewedAt: nil,
                verdictValue: nil,
                verdictDecidedAt: nil,
                flaggedForDeletion: false,
                flaggedAt: nil
            )
            if record.reviewedAt == nil { record.reviewedAt = now }
            var written: Verdict?
            if let value = decision.value {
                record.verdictValue = value
                record.verdictDecidedAt = now
                // Mutual exclusivity: hearting clears any deletion flag.
                if value == .favourite {
                    record.flaggedForDeletion = false
                    record.flaggedAt = nil
                }
                written = Verdict(assetId: assetId, value: value, decidedAt: now, push: .pending)
            }
            try record.save(db)
            return VerdictBook.Entry(
                assetId: assetId,
                decision: decision,
                before: beforeVerdict,
                reviewedBefore: existing?.reviewedAt,
                written: written
            )
        }
    }

    func clearVerdict(for assetId: String) async throws {
        try await database.writer.write { db in
            guard var record = try LocalPhotoStateRecord.fetchOne(db, key: assetId) else { return }
            record.verdictValue = nil
            record.verdictDecidedAt = nil
            try record.save(db)
        }
    }

    func undoDecision(_ entry: VerdictBook.Entry) async throws {
        try await database.writer.write { db in
            guard var record = try LocalPhotoStateRecord.fetchOne(db, key: entry.assetId) else { return }
            if entry.decision != .pass {
                record.verdictValue = entry.before?.value
                record.verdictDecidedAt = entry.before?.decidedAt
            }
            if entry.reviewedBefore == nil {
                record.reviewedAt = nil
            }
            try record.save(db)
        }
    }

    @discardableResult
    func toggleFavourite(for assetId: String) async throws -> VerdictValue? {
        let now = dateSource.now()
        let assets = await library.fetchAllImages()
        guard let asset = assets.first(where: { $0.id == assetId }) else { return nil }

        return try await database.writer.write { db in
            var record = try LocalPhotoStateRecord.fetchOne(db, key: assetId) ?? LocalPhotoStateRecord(
                assetId: assetId,
                month: asset.month.string,
                reviewedAt: nil,
                verdictValue: nil,
                verdictDecidedAt: nil,
                flaggedForDeletion: false,
                flaggedAt: nil
            )
            if record.flaggedForDeletion {
                // Mutual exclusivity: hearting a flagged photo unflags it first.
                record.flaggedForDeletion = false
                record.flaggedAt = nil
                if record.reviewedAt == nil { record.reviewedAt = now }
                if asset.isFavorite {
                    record.verdictValue = nil
                    record.verdictDecidedAt = nil
                    try record.save(db)
                    return nil
                } else {
                    record.verdictValue = .favourite
                    record.verdictDecidedAt = now
                    try record.save(db)
                    return .favourite
                }
            }
            switch FavouriteToggle.outcome(verdict: record.verdictValue, serverFavourite: asset.isFavorite) {
            case .clear:
                record.verdictValue = nil
                record.verdictDecidedAt = nil
                try record.save(db)
                return nil
            case .set(let value):
                record.verdictValue = value
                record.verdictDecidedAt = now
                if record.reviewedAt == nil { record.reviewedAt = now }
                try record.save(db)
                return value
            }
        }
    }

    /// Marks or unmarks a photo for the deletion review bin. Enforces mutual exclusivity with
    /// pending favourite verdicts.
    func setFlaggedForDeletion(_ flagged: Bool, for assetId: String) async throws {
        let now = dateSource.now()
        let monthString = await monthString(for: assetId)
        try await database.writer.write { db in
            var record = try LocalPhotoStateRecord.fetchOne(db, key: assetId) ?? LocalPhotoStateRecord(
                assetId: assetId,
                month: monthString,
                reviewedAt: nil,
                verdictValue: nil,
                verdictDecidedAt: nil,
                flaggedForDeletion: false,
                flaggedAt: nil
            )
            record.flaggedForDeletion = flagged
            record.flaggedAt = flagged ? now : nil
            if flagged {
                if record.reviewedAt == nil { record.reviewedAt = now }
                if record.verdictValue == .favourite {
                    record.verdictValue = nil
                    record.verdictDecidedAt = nil
                }
            }
            try record.save(db)
        }
    }

    func clearAllDeletionFlags() async throws {
        try await database.writer.write { db in
            try db.execute(sql: "UPDATE localPhotoState SET flaggedForDeletion = 0, flaggedAt = NULL WHERE flaggedForDeletion = 1")
        }
    }

    // MARK: - Applying Batched PhotoKit Mutations

    /// Returns asset IDs that currently have a pending `.favourite` (true) decision waiting to save.
    func pendingPositiveFavoriteIds() async throws -> [String] {
        try await database.writer.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT assetId FROM localPhotoState WHERE flaggedForDeletion = 0 AND verdictValue = ?",
                arguments: [VerdictValue.favourite.rawValue]
            )
        }
    }

    /// Applies all pending favourite changes to Apple Photos in a single `performChanges` batch
    /// (so iOS presents at most one confirmation sheet) and clears the applied verdicts.
    @discardableResult
    func applyPendingFavorites() async throws -> Int {
        let assets = await library.fetchAllImages()
        let assetById = Dictionary(assets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let states = try await database.writer.read { db in
            try LocalPhotoStateRecord
                .filter(Column("verdictValue") != nil && Column("flaggedForDeletion") == false)
                .fetchAll(db)
        }

        var setTrue: [String] = []
        var setFalse: [String] = []
        var redundantIds: [String] = []

        for state in states {
            guard let verdict = state.verdictValue, let asset = assetById[state.assetId] else {
                redundantIds.append(state.assetId)
                continue
            }
            if verdict.isFavourite == asset.isFavorite {
                redundantIds.append(state.assetId)
            } else if verdict == .favourite {
                setTrue.append(state.assetId)
            } else {
                setFalse.append(state.assetId)
            }
        }

        let applied = setTrue + setFalse
        if !applied.isEmpty {
            try await library.applyFavorites(setTrue: setTrue, setFalse: setFalse)
        }

        let toClear = applied + redundantIds
        if !toClear.isEmpty {
            try await database.writer.write { db in
                for id in toClear {
                    try db.execute(
                        sql: "UPDATE localPhotoState SET verdictValue = NULL, verdictDecidedAt = NULL WHERE assetId = ?",
                        arguments: [id]
                    )
                }
            }
        }
        return applied.count
    }

    /// Moves all flagged photos (or a specific subset) to iOS Recently Deleted in a single
    /// `PHAssetChangeRequest.deleteAssets` batch, then removes their local tracking rows.
    @discardableResult
    func deleteFlaggedAssets(ids: [String]? = nil) async throws -> Int {
        let targetIds: [String]
        if let ids {
            // Only ever photos marked for deletion, whoever asks: a list of ids is a subset of
            // the deletion queue, never a way around it.
            let wanted = Set(ids)
            let flagged = try await database.writer.read { db in
                try LocalPhotoStateRecord
                    .filter(Column("flaggedForDeletion") == true)
                    .fetchAll(db)
                    .map(\.assetId)
            }
            targetIds = flagged.filter { wanted.contains($0) }
        } else {
            let snap = try await snapshot()
            targetIds = snap.flaggedForDeletion.map(\.id)
        }
        guard !targetIds.isEmpty else { return 0 }
        try await library.deleteAssets(ids: targetIds)
        try await database.writer.write { db in
            try LocalPhotoStateRecord.deleteAll(db, keys: targetIds)
        }
        return targetIds.count
    }

    // MARK: - Month Completion

    func markDone(_ month: MonthKey) async throws {
        let now = dateSource.now()
        let assets = await library.fetchAllImages().filter { $0.month == month }
        try await database.writer.write { db in
            var scope = try LocalScopeRecord.fetchOne(db, key: month.string)
                ?? LocalScopeRecord(month: month.string, cursorIndex: 0, markedDoneAt: nil)
            scope.markedDoneAt = now
            try scope.save(db)

            for asset in assets {
                if var existing = try LocalPhotoStateRecord.fetchOne(db, key: asset.id) {
                    if existing.reviewedAt == nil {
                        existing.reviewedAt = now
                        try existing.save(db)
                    }
                } else {
                    try LocalPhotoStateRecord(
                        assetId: asset.id,
                        month: month.string,
                        reviewedAt: now,
                        verdictValue: nil,
                        verdictDecidedAt: nil,
                        flaggedForDeletion: false,
                        flaggedAt: nil
                    ).save(db)
                }
            }
        }
    }

    func reopen(_ month: MonthKey) async throws {
        try await database.writer.write { db in
            guard var scope = try LocalScopeRecord.fetchOne(db, key: month.string),
                  let stamped = scope.markedDoneAt else { return }
            scope.markedDoneAt = nil
            try scope.save(db)
            try db.execute(
                sql: "UPDATE localPhotoState SET reviewedAt = NULL WHERE month = ? AND reviewedAt = ? AND verdictValue IS NULL AND flaggedForDeletion = 0",
                arguments: [month.string, stamped]
            )
        }
    }

    // MARK: - Counts & Helpers

    func pendingFavoriteCount() async -> Int {
        (try? await snapshot().pendingFavoriteCount) ?? 0
    }

    func flaggedForDeletionCount() async -> Int {
        (try? await database.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM localPhotoState WHERE flaggedForDeletion = 1") ?? 0
        }) ?? 0
    }

    func nextMonth(after current: MonthKey?) async -> NextMonth.Pick? {
        guard let snap = try? await snapshot() else { return nil }
        let summaries = snap.months.map { $0.asScopeSummary() }
        return NextMonth.pick(from: summaries, after: current)
    }

    private func monthString(for assetId: String) async -> String {
        if let existing = try? await database.writer.read({ db in
            try LocalPhotoStateRecord.fetchOne(db, key: assetId)?.month
        }) {
            return existing
        }
        let assets = await library.fetchAllImages()
        if let found = assets.first(where: { $0.id == assetId }) {
            return found.month.string
        }
        return dateSource.currentMonth.string
    }

    private static func makeRow(
        asset: LocalAssetMetadata,
        state: LocalPhotoStateRecord?,
        immichReviewedAt: Date? = nil
    ) -> PhotoRow {
        let flagged = state?.flaggedForDeletion ?? false
        let rawVerdict = flagged ? nil : state?.verdictValue
        // If Apple Photos already matches the stored verdict, treat it as synced (no pending badge).
        let effectiveVerdict: VerdictValue? = {
            guard let rawVerdict else { return nil }
            return rawVerdict.isFavourite == asset.isFavorite ? nil : rawVerdict
        }()
        return PhotoRow(
            id: asset.id,
            scopeMonth: asset.month.string,
            fileCreatedAt: asset.creationDate,
            localDateTime: asset.localDateTime,
            width: asset.width,
            height: asset.height,
            serverFavorite: asset.isFavorite,
            favoriteAtSync: asset.isFavorite,
            reviewedAt: state?.reviewedAt ?? immichReviewedAt,
            missingSince: nil,
            copyState: .local,
            copyParked: false,
            verdictValue: effectiveVerdict,
            verdictPush: effectiveVerdict == nil ? nil : .pending,
            source: .local,
            flaggedForDeletion: flagged,
            fileBytes: asset.fileBytes
        )
    }
}

/// Fast, offline index of Immich assets already marked `reviewedAt != nil` (plus whole months
/// marked done via `scope.markedDoneAt`) in FastCulli's local SQLite database. Used only when
/// `SettingsStore.syncImmichReviewedToLocal` is enabled — covers both new and past Immich culls.
private struct ImmichReviewedLookup: Sendable {
    private struct Entry: Sendable {
        var fileCreatedAt: Date
        var width: Int
        var height: Int
        var reviewedAt: Date
    }

    private var byDeviceId: [String: Date]
    private var bySecond: [Int64: [Entry]]
    private var markedDoneMonths: [String: Date]

    static func load(from db: Database) throws -> ImmichReviewedLookup {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT fileCreatedAt, width, height, deviceAssetId, reviewedAt
                FROM asset
                WHERE reviewedAt IS NOT NULL
                """
        )
        let doneRows = try Row.fetchAll(
            db,
            sql: "SELECT month, markedDoneAt FROM scope WHERE markedDoneAt IS NOT NULL"
        )

        var byDeviceId: [String: Date] = [:]
        var bySecond: [Int64: [Entry]] = [:]
        bySecond.reserveCapacity(rows.count)

        for row in rows {
            guard let fileCreatedAt: Date = row["fileCreatedAt"],
                  let reviewedAt: Date = row["reviewedAt"] else { continue }
            let width: Int = row["width"]
            let height: Int = row["height"]
            if let deviceId: String = row["deviceAssetId"], !deviceId.isEmpty {
                byDeviceId[deviceId] = reviewedAt
            }
            let bucket = Int64(fileCreatedAt.timeIntervalSince1970.rounded())
            bySecond[bucket, default: []].append(
                Entry(fileCreatedAt: fileCreatedAt, width: width, height: height, reviewedAt: reviewedAt)
            )
        }

        var markedDoneMonths: [String: Date] = [:]
        for row in doneRows {
            if let month: String = row["month"], let stamped: Date = row["markedDoneAt"] {
                markedDoneMonths[month] = stamped
            }
        }
        return ImmichReviewedLookup(byDeviceId: byDeviceId, bySecond: bySecond, markedDoneMonths: markedDoneMonths)
    }

    func reviewedAt(for local: LocalAssetMetadata) -> Date? {
        if let exact = byDeviceId[local.id] {
            return exact
        }
        let center = Int64(local.creationDate.timeIntervalSince1970.rounded())
        var zeroDimMatches: [Date] = []
        for delta in Int64(-2)...Int64(2) {
            guard let bucket = bySecond[center + delta] else { continue }
            for entry in bucket {
                let dt = abs(local.creationDate.timeIntervalSince(entry.fileCreatedAt))
                guard dt <= ImmichFavoriteMatcher.timestampToleranceSeconds else { continue }
                if entry.width > 0, entry.height > 0, local.width > 0, local.height > 0 {
                    if (entry.width == local.width && entry.height == local.height)
                        || (entry.width == local.height && entry.height == local.width) {
                        return entry.reviewedAt
                    }
                } else if dt <= 1.0 {
                    zeroDimMatches.append(entry.reviewedAt)
                }
            }
        }
        if zeroDimMatches.count == 1 {
            return zeroDimMatches[0]
        }
        if let monthDone = markedDoneMonths[local.month.string] {
            return monthDone
        }
        return nil
    }
}
