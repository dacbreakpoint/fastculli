import Foundation
import GRDB

/// One Immich favourite that matched a photo already in the user's on-device Apple Photos library
/// and is not yet hearted there.
struct MatchedFavoriteToSync: Sendable, Equatable, Identifiable {
    enum MatchKind: String, Sendable, Equatable {
        /// Exact `PHAsset.localIdentifier == immich.deviceAssetId` match.
        case deviceId
        /// Matched by capture timestamp (±2 s) + pixel dimensions (and filename on burst ties).
        case metadata
    }

    var localAsset: LocalAssetMetadata
    var immichAssetId: String
    var kind: MatchKind

    var id: String { localAsset.id }
}

/// Summary of an additive `Immich ♥ → Apple Photos ♥` scan.
struct ImmichFavoriteSyncPlan: Sendable, Equatable {
    var scopeMonth: MonthKey?
    var totalImmichFavorites: Int
    /// Matched photos on this device that are NOT hearted in Apple Photos yet.
    var toHeart: [MatchedFavoriteToSync]
    /// Matched photos on this device that are ALREADY hearted in Apple Photos.
    var alreadyHeartedCount: Int
    /// Immich favourites that do not exist in this device's Apple Photos library (skipped, never downloaded).
    var notOnDeviceCount: Int
    /// Burst ties that could not be disambiguated safely (skipped rather than guessing).
    var ambiguousCount: Int

    var matchedOnDeviceCount: Int {
        toHeart.count + alreadyHeartedCount
    }
}

/// Pure, deterministic matcher intersecting Immich favourites with the user's on-device Apple
/// Photos library. Never downloads or creates anything; only identifies existing on-device photos.
enum ImmichFavoriteMatcher {
    /// Maximum timestamp delta (in seconds) for the metadata fallback match.
    static let timestampToleranceSeconds: TimeInterval = 2.0

    static func match(
        immichFavorites: [ImmichAsset],
        localAssets: [LocalAssetMetadata],
        scopeMonth: MonthKey? = nil,
        resolveFilename: @Sendable (String) async -> String? = { _ in nil }
    ) async -> ImmichFavoriteSyncPlan {
        let localById = Dictionary(localAssets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // Bucket local assets by integer UTC second so ±2 s lookup is O(1) even for 50k+ photos.
        var bySecond: [Int64: [LocalAssetMetadata]] = [:]
        bySecond.reserveCapacity(localAssets.count)
        for asset in localAssets {
            let bucket = Int64(asset.creationDate.timeIntervalSince1970.rounded())
            bySecond[bucket, default: []].append(asset)
        }

        var matchedLocalIds: Set<String> = []
        var toHeart: [MatchedFavoriteToSync] = []
        var alreadyHearted = 0
        var notOnDevice = 0
        var ambiguous = 0

        for immich in immichFavorites where immich.isFavorite {
            // Pass 1: Exact `deviceAssetId` == `PHAsset.localIdentifier`.
            if let deviceId = immich.deviceAssetId, !deviceId.isEmpty,
               let exact = localById[deviceId] {
                recordMatch(
                    exact,
                    immichId: immich.id,
                    kind: .deviceId,
                    seen: &matchedLocalIds,
                    toHeart: &toHeart,
                    alreadyHearted: &alreadyHearted
                )
                continue
            }

            // Pass 2: Timestamp (±2 s) + pixel dimensions (with filename tie-breaker for bursts).
            let center = Int64(immich.fileCreatedAt.timeIntervalSince1970.rounded())
            var candidates: [LocalAssetMetadata] = []
            for delta in Int64(-2)...Int64(2) {
                guard let bucket = bySecond[center + delta] else { continue }
                for local in bucket {
                    guard abs(local.creationDate.timeIntervalSince(immich.fileCreatedAt)) <= timestampToleranceSeconds else {
                        continue
                    }
                    if dimensionsMatch(immich: immich, local: local) {
                        candidates.append(local)
                    }
                }
            }

            if candidates.isEmpty {
                notOnDevice += 1
                continue
            }

            if candidates.count == 1, let only = candidates.first {
                recordMatch(
                    only,
                    immichId: immich.id,
                    kind: .metadata,
                    seen: &matchedLocalIds,
                    toHeart: &toHeart,
                    alreadyHearted: &alreadyHearted
                )
                continue
            }

            // Multiple photos within ±2 s with identical dimensions (e.g. burst): tie-break by filename.
            if let wantedName = normalizedFilename(immich.originalFileName) {
                var filenameMatches: [LocalAssetMetadata] = []
                for candidate in candidates {
                    if let localName = normalizedFilename(await resolveFilename(candidate.id)),
                       localName == wantedName {
                        filenameMatches.append(candidate)
                    }
                }
                if filenameMatches.count == 1, let winner = filenameMatches.first {
                    recordMatch(
                        winner,
                        immichId: immich.id,
                        kind: .metadata,
                        seen: &matchedLocalIds,
                        toHeart: &toHeart,
                        alreadyHearted: &alreadyHearted
                    )
                    continue
                }
            }

            ambiguous += 1
        }

        // Order newest first for the preview grid.
        toHeart.sort { ($0.localAsset.creationDate, $0.id) > ($1.localAsset.creationDate, $1.id) }

        return ImmichFavoriteSyncPlan(
            scopeMonth: scopeMonth,
            totalImmichFavorites: immichFavorites.count(where: \.isFavorite),
            toHeart: toHeart,
            alreadyHeartedCount: alreadyHearted,
            notOnDeviceCount: notOnDevice,
            ambiguousCount: ambiguous
        )
    }

    private static func recordMatch(
        _ local: LocalAssetMetadata,
        immichId: String,
        kind: MatchedFavoriteToSync.MatchKind,
        seen: inout Set<String>,
        toHeart: inout [MatchedFavoriteToSync],
        alreadyHearted: inout Int
    ) {
        guard seen.insert(local.id).inserted else { return }
        if local.isFavorite {
            alreadyHearted += 1
        } else {
            toHeart.append(MatchedFavoriteToSync(localAsset: local, immichAssetId: immichId, kind: kind))
        }
    }

    /// Matches dimensions cleanly, accounting for orientation swaps (width×height or height×width)
    /// when both sides report non-zero pixel dimensions.
    private static func dimensionsMatch(immich: ImmichAsset, local: LocalAssetMetadata) -> Bool {
        guard let iw = immich.width, let ih = immich.height, iw > 0, ih > 0,
              local.width > 0, local.height > 0 else {
            return false
        }
        return (iw == local.width && ih == local.height) || (iw == local.height && ih == local.width)
    }

    /// Compares file stem case-insensitively so `IMG_1234.HEIC` and `IMG_1234.JPG` match if transcoded.
    private static func normalizedFilename(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let base = (trimmed as NSString).deletingPathExtension
        return (base.isEmpty ? trimmed : base).lowercased()
    }
}

/// Coordinates scanning Immich favourites and applying matched hearts to Apple Photos in one
/// additive `PHPhotoLibrary.performChanges` batch.
struct ImmichToLocalFavoriteSync: Sendable {
    let client: ImmichClient
    let library: any LocalPhotoLibrary
    let database: AppDatabase

    func scan(month: MonthKey? = nil) async throws -> ImmichFavoriteSyncPlan {
        async let immichTask = client.allFavoriteAssets(in: month)
        async let localTask = library.fetchAllImages()
        let (immichFavorites, allLocal) = try await (immichTask, localTask)
        let scopedLocal = month.map { target in allLocal.filter { $0.month == target } } ?? allLocal
        let library = self.library
        return await ImmichFavoriteMatcher.match(
            immichFavorites: immichFavorites,
            localAssets: scopedLocal,
            scopeMonth: month,
            resolveFilename: { id in await library.originalFilename(for: id) }
        )
    }

    /// Additive only: sets `isFavorite = true` for every selected matched local asset in one
    /// single PhotoKit `performChanges` batch. Never removes existing Apple Photos favourites.
    @discardableResult
    func apply(_ plan: ImmichFavoriteSyncPlan, selectedIds: Set<String>? = nil) async throws -> Int {
        let ids: [String] = plan.toHeart.map(\.id).filter { id in
            selectedIds.map { $0.contains(id) } ?? true
        }
        guard !ids.isEmpty else { return 0 }
        try await library.applyFavorites(setTrue: ids, setFalse: [])

        // Clear any pending local favourite verdicts for these IDs since Apple Photos now holds true.
        try? await database.writer.write { db in
            for id in ids {
                try db.execute(
                    sql: "UPDATE localPhotoState SET verdictValue = NULL, verdictDecidedAt = NULL WHERE assetId = ?",
                    arguments: [id]
                )
            }
        }
        return ids.count
    }
}

// MARK: - Bi-Directional Additive Heart Sync

/// One local Apple Photos favourite that matched an Immich photo not yet hearted on the server.
struct MatchedLocalFavoriteForImmich: Sendable, Equatable, Identifiable {
    var localAsset: LocalAssetMetadata
    var immichAssetId: String
    var kind: MatchedFavoriteToSync.MatchKind

    var id: String { immichAssetId }
}

/// Unified additive plan covering `Immich → Apple Photos`, `Apple Photos → Immich`, or both.
/// Never removes any favourite on either side and never downloads or deletes any asset.
struct HeartSyncPlan: Sendable, Equatable {
    var direction: HeartSyncDirection
    var scopeLabel: String
    /// Matched Immich favourites to heart in Apple Photos.
    var toHeartInPhotos: [MatchedFavoriteToSync]
    /// Matched Apple Photos favourites to heart on Immich.
    var toHeartOnImmich: [MatchedLocalFavoriteForImmich]
    var alreadyHeartedInPhotosCount: Int
    var alreadyHeartedOnImmichCount: Int
    var notOnDeviceCount: Int
    var notOnImmichCount: Int
    var ambiguousCount: Int

    var totalToApply: Int {
        toHeartInPhotos.count + toHeartOnImmich.count
    }
}

extension ImmichFavoriteMatcher {
    /// Pure reverse additive matcher: intersects local Apple Photos favourites with Immich stills
    /// to find server photos that are not yet hearted on Immich.
    static func matchLocalFavoritesToImmich(
        localAssets: [LocalAssetMetadata],
        immichAssets: [ImmichAsset],
        resolveFilename: @Sendable (String) async -> String? = { _ in nil }
    ) async -> (toHeartOnImmich: [MatchedLocalFavoriteForImmich], alreadyHearted: Int, notOnImmich: Int, ambiguous: Int) {
        let localFavorites = localAssets.filter(\.isFavorite)
        guard !localFavorites.isEmpty else {
            return ([], 0, 0, 0)
        }

        // Index Immich assets by deviceAssetId and by integer UTC second for O(1) lookup.
        var immichByDeviceId: [String: ImmichAsset] = [:]
        var immichBySecond: [Int64: [ImmichAsset]] = [:]
        immichBySecond.reserveCapacity(immichAssets.count)
        for asset in immichAssets {
            if let devId = asset.deviceAssetId, !devId.isEmpty, immichByDeviceId[devId] == nil {
                immichByDeviceId[devId] = asset
            }
            let bucket = Int64(asset.fileCreatedAt.timeIntervalSince1970.rounded())
            immichBySecond[bucket, default: []].append(asset)
        }

        var seenImmichIds: Set<String> = []
        var toHeart: [MatchedLocalFavoriteForImmich] = []
        var alreadyHearted = 0
        var notOnImmich = 0
        var ambiguous = 0

        for local in localFavorites {
            // Pass 1: exact `PHAsset.localIdentifier == immich.deviceAssetId`
            if let exact = immichByDeviceId[local.id] {
                if seenImmichIds.insert(exact.id).inserted {
                    if exact.isFavorite {
                        alreadyHearted += 1
                    } else {
                        toHeart.append(MatchedLocalFavoriteForImmich(localAsset: local, immichAssetId: exact.id, kind: .deviceId))
                    }
                }
                continue
            }

            // Pass 2: timestamp (±2 s) + pixel dimensions
            let center = Int64(local.creationDate.timeIntervalSince1970.rounded())
            var candidates: [ImmichAsset] = []
            for delta in Int64(-2)...Int64(2) {
                guard let bucket = immichBySecond[center + delta] else { continue }
                for immich in bucket {
                    guard abs(local.creationDate.timeIntervalSince(immich.fileCreatedAt)) <= timestampToleranceSeconds else {
                        continue
                    }
                    if dimensionsMatch(immich: immich, local: local) {
                        candidates.append(immich)
                    }
                }
            }

            if candidates.isEmpty {
                notOnImmich += 1
                continue
            }

            if candidates.count == 1, let only = candidates.first {
                if seenImmichIds.insert(only.id).inserted {
                    if only.isFavorite {
                        alreadyHearted += 1
                    } else {
                        toHeart.append(MatchedLocalFavoriteForImmich(localAsset: local, immichAssetId: only.id, kind: .metadata))
                    }
                }
                continue
            }

            // Tie-break bursts by filename.
            if let localName = normalizedFilename(await resolveFilename(local.id)) {
                let matches = candidates.filter { normalizedFilename($0.originalFileName) == localName }
                if matches.count == 1, let winner = matches.first {
                    if seenImmichIds.insert(winner.id).inserted {
                        if winner.isFavorite {
                            alreadyHearted += 1
                        } else {
                            toHeart.append(MatchedLocalFavoriteForImmich(localAsset: local, immichAssetId: winner.id, kind: .metadata))
                        }
                    }
                    continue
                }
            }

            ambiguous += 1
        }

        toHeart.sort { ($0.localAsset.creationDate, $0.id) > ($1.localAsset.creationDate, $1.id) }
        return (toHeart, alreadyHearted, notOnImmich, ambiguous)
    }
}

/// Fast, scoped, bi-directional additive Heart Sync engine.
/// Clamps Immich favourite queries to the phone's actual date span, checks FastCulli's local GRDB
/// cache first, and queries only tight timestamp clusters (in parallel batches) for `Phone → Immich`
/// so large Immich servers are never full-scanned. Strictly additive (`isFavorite = true` only).
struct HeartSyncEngine: Sendable {
    let client: ImmichClient
    let library: any LocalPhotoLibrary
    let database: AppDatabase

    struct TimeWindow: Sendable, Equatable {
        var start: Date
        var end: Date
    }

    /// Groups sorted timestamps into tight `[min - padding, max + padding]` windows, merging nearby
    /// shots within `mergeGapSeconds`. If there are more than `maxClusters` windows, collapses to
    /// one tight window per distinct calendar month so we never issue excessive tiny requests.
    static func buildTimestampClusters(
        for assets: [LocalAssetMetadata],
        mergeGapSeconds: TimeInterval = 900,
        paddingSeconds: TimeInterval = 5,
        maxClusters: Int = 24
    ) -> [TimeWindow] {
        guard !assets.isEmpty else { return [] }
        let sorted = assets.sorted { $0.creationDate < $1.creationDate }

        var clusters: [TimeWindow] = []
        var curStart = sorted[0].creationDate
        var curEnd = sorted[0].creationDate

        for asset in sorted.dropFirst() {
            if asset.creationDate.timeIntervalSince(curEnd) <= mergeGapSeconds {
                curEnd = max(curEnd, asset.creationDate)
            } else {
                clusters.append(TimeWindow(
                    start: curStart.addingTimeInterval(-paddingSeconds),
                    end: curEnd.addingTimeInterval(paddingSeconds)
                ))
                curStart = asset.creationDate
                curEnd = asset.creationDate
            }
        }
        clusters.append(TimeWindow(
            start: curStart.addingTimeInterval(-paddingSeconds),
            end: curEnd.addingTimeInterval(paddingSeconds)
        ))

        if clusters.count <= maxClusters {
            return clusters
        }

        // Dense favourites across many days: group by distinct MonthKey, clamped to each month's
        // actual min..max favourite timestamps.
        let byMonth = Dictionary(grouping: sorted, by: \.month)
        return byMonth.keys.sorted().compactMap { month -> TimeWindow? in
            guard let items = byMonth[month],
                  let first = items.first?.creationDate,
                  let last = items.last?.creationDate else { return nil }
            return TimeWindow(
                start: first.addingTimeInterval(-paddingSeconds),
                end: last.addingTimeInterval(paddingSeconds)
            )
        }
    }

    func scan(
        direction: HeartSyncDirection,
        scope: HeartSyncScope,
        explicitMonth: MonthKey? = nil,
        today: MonthKey,
        cachedLocalAssets: [LocalAssetMetadata]? = nil,
        onProgress: (@Sendable (String) -> Void)? = nil
    ) async throws -> HeartSyncPlan {
        let requestedFrom: Date?
        let requestedTo: Date?
        let scopeLabel: String
        if let explicitMonth {
            requestedFrom = explicitMonth.startUTC
            requestedTo = explicitMonth.endUTC
            scopeLabel = MonthText.long(explicitMonth)
        } else {
            requestedFrom = scope.startDate(relativeTo: today)
            requestedTo = nil
            scopeLabel = scope.shortTitle
        }

        onProgress?("Reading photos on this device…")
        let allLocal: [LocalAssetMetadata]
        if let cachedLocalAssets, !cachedLocalAssets.isEmpty {
            allLocal = cachedLocalAssets
        } else {
            allLocal = await library.fetchAllImages()
        }

        let scopedLocal: [LocalAssetMetadata] = allLocal.filter { asset in
            if let explicitMonth {
                return asset.month == explicitMonth
            }
            return scope.includes(month: asset.month, relativeTo: today)
        }

        guard !scopedLocal.isEmpty,
              let minLocalDate = scopedLocal.map(\.creationDate).min(),
              let maxLocalDate = scopedLocal.map(\.creationDate).max() else {
            return HeartSyncPlan(
                direction: direction,
                scopeLabel: scopeLabel,
                toHeartInPhotos: [],
                toHeartOnImmich: [],
                alreadyHeartedInPhotosCount: 0,
                alreadyHeartedOnImmichCount: 0,
                notOnDeviceCount: 0,
                notOnImmichCount: 0,
                ambiguousCount: 0
            )
        }

        // Clamp the Immich query window to the phone's actual photo date span so Immich never
        // sends metadata from years that don't exist on this device.
        let clampedFrom = max(requestedFrom ?? .distantPast, minLocalDate.addingTimeInterval(-60))
        let clampedTo = min(requestedTo ?? .distantFuture, maxLocalDate.addingTimeInterval(60))

        let library = self.library

        var toHeartInPhotos: [MatchedFavoriteToSync] = []
        var alreadyInPhotos = 0
        var notOnDevice = 0
        var toHeartOnImmich: [MatchedLocalFavoriteForImmich] = []
        var alreadyOnImmich = 0
        var notOnImmich = 0
        var ambiguous = 0

        var fetchedImmichFavs: [ImmichAsset] = []

        // 1. Forward direction: Immich ♥ -> Apple Photos ♥ (favourites only, clamped to phone dates).
        if direction.includesImmichToPhotos {
            onProgress?("Fetching Immich favourites in phone date range…")
            fetchedImmichFavs = try await client.favoriteAssets(from: clampedFrom, to: clampedTo) { count in
                onProgress?("Fetched \(count) Immich favourites…")
            }
            onProgress?("Matching against \(scopedLocal.count) local photos…")
            let forward = await ImmichFavoriteMatcher.match(
                immichFavorites: fetchedImmichFavs,
                localAssets: scopedLocal,
                scopeMonth: explicitMonth,
                resolveFilename: { id in await library.originalFilename(for: id) }
            )
            toHeartInPhotos = forward.toHeart
            alreadyInPhotos = forward.alreadyHeartedCount
            notOnDevice = forward.notOnDeviceCount
            ambiguous += forward.ambiguousCount
        }

        // 2. Reverse direction: Apple Photos ♥ -> Immich ♥ (local cache first, then tight timestamp clusters).
        if direction.includesPhotosToImmich {
            let localFavorites = scopedLocal.filter(\.isFavorite)
            if !localFavorites.isEmpty {
                onProgress?("Checking local Immich cache for \(localFavorites.count) phone hearts…")
                var candidateById: [String: ImmichAsset] = [:]
                for fav in fetchedImmichFavs {
                    candidateById[fav.id] = fav
                }
                let cachedImmich = loadCachedImmichAssets(from: clampedFrom, to: clampedTo)
                for cached in cachedImmich where candidateById[cached.id] == nil {
                    candidateById[cached.id] = cached
                }

                // See which local favourites already matched in cache or fetched Immich favourites.
                let preMatchedLocalIds = await matchedLocalIds(
                    localFavorites: localFavorites,
                    against: Array(candidateById.values),
                    resolveFilename: { id in await library.originalFilename(for: id) }
                )
                let remaining = localFavorites.filter { !preMatchedLocalIds.contains($0.id) }

                if !remaining.isEmpty {
                    let clusters = Self.buildTimestampClusters(for: remaining)
                    let fetchedFromClusters = try await fetchClusters(clusters, onProgress: onProgress)
                    for asset in fetchedFromClusters {
                        // Live server state overrides cached metadata.
                        candidateById[asset.id] = asset
                    }
                }

                onProgress?("Matching Apple Photos favourites with Immich…")
                let reverse = await ImmichFavoriteMatcher.matchLocalFavoritesToImmich(
                    localAssets: localFavorites,
                    immichAssets: Array(candidateById.values),
                    resolveFilename: { id in await library.originalFilename(for: id) }
                )
                toHeartOnImmich = reverse.toHeartOnImmich
                alreadyOnImmich = reverse.alreadyHearted
                notOnImmich = reverse.notOnImmich
                ambiguous += reverse.ambiguous
            }
        }

        return HeartSyncPlan(
            direction: direction,
            scopeLabel: scopeLabel,
            toHeartInPhotos: toHeartInPhotos,
            toHeartOnImmich: toHeartOnImmich,
            alreadyHeartedInPhotosCount: alreadyInPhotos,
            alreadyHeartedOnImmichCount: alreadyOnImmich,
            notOnDeviceCount: notOnDevice,
            notOnImmichCount: notOnImmich,
            ambiguousCount: ambiguous
        )
    }

    private func loadCachedImmichAssets(from: Date, to: Date) -> [ImmichAsset] {
        (try? database.writer.read { db in
            let records = try Asset
                .filter(Column("fileCreatedAt") >= from && Column("fileCreatedAt") <= to && Column("missingSince") == nil)
                .fetchAll(db)
            return records.map { rec in
                ImmichAsset(
                    id: rec.id,
                    type: SearchRequest.stillType,
                    fileCreatedAt: rec.fileCreatedAt,
                    localDateTime: rec.localDateTime,
                    updatedAt: rec.updatedAt,
                    isFavorite: rec.serverFavorite,
                    visibility: SearchRequest.timelineVisibility,
                    isArchived: false,
                    width: rec.width,
                    height: rec.height,
                    thumbhash: rec.thumbhash,
                    checksum: rec.checksum,
                    deviceAssetId: rec.deviceAssetId,
                    originalFileName: nil,
                    exifInfo: nil
                )
            }
        }) ?? []
    }

    private func matchedLocalIds(
        localFavorites: [LocalAssetMetadata],
        against immichAssets: [ImmichAsset],
        resolveFilename: @Sendable (String) async -> String?
    ) async -> Set<String> {
        guard !immichAssets.isEmpty else { return [] }
        let check = await ImmichFavoriteMatcher.matchLocalFavoritesToImmich(
            localAssets: localFavorites,
            immichAssets: immichAssets,
            resolveFilename: resolveFilename
        )
        var ids = Set(check.toHeartOnImmich.map(\.localAsset.id))
        // Also skip local favourites already known to be hearted on Immich via exact deviceId or timestamp+dims.
        let favImmich = immichAssets.filter(\.isFavorite)
        if !favImmich.isEmpty {
            let favByDev = Set(favImmich.compactMap(\.deviceAssetId))
            var favBySec: [Int64: [ImmichAsset]] = [:]
            for asset in favImmich {
                let b = Int64(asset.fileCreatedAt.timeIntervalSince1970.rounded())
                favBySec[b, default: []].append(asset)
            }
            for local in localFavorites where !ids.contains(local.id) {
                if favByDev.contains(local.id) {
                    ids.insert(local.id)
                    continue
                }
                let center = Int64(local.creationDate.timeIntervalSince1970.rounded())
                outer: for d in Int64(-2)...Int64(2) {
                    for candidate in favBySec[center + d] ?? [] {
                        if abs(local.creationDate.timeIntervalSince(candidate.fileCreatedAt)) <= ImmichFavoriteMatcher.timestampToleranceSeconds,
                           let iw = candidate.width, let ih = candidate.height, iw > 0, ih > 0,
                           (iw == local.width && ih == local.height) || (iw == local.height && ih == local.width) {
                            ids.insert(local.id)
                            break outer
                        }
                    }
                }
            }
        }
        return ids
    }

    /// Fetches tight timestamp windows in parallel batches (max 4 concurrent requests) with live progress.
    private func fetchClusters(
        _ clusters: [TimeWindow],
        onProgress: (@Sendable (String) -> Void)?
    ) async throws -> [ImmichAsset] {
        guard !clusters.isEmpty else { return [] }
        let total = clusters.count
        var results: [ImmichAsset] = []
        var completed = 0
        let batchSize = 4

        onProgress?("Checking \(total) time \(total == 1 ? "window" : "windows") on Immich…")
        for start in stride(from: 0, to: total, by: batchSize) {
            try Task.checkCancellation()
            let slice = Array(clusters[start..<min(start + batchSize, total)])
            let client = self.client
            let batchAssets = try await withThrowingTaskGroup(of: [ImmichAsset].self) { group in
                for window in slice {
                    group.addTask {
                        try await client.stillAssets(from: window.start, to: window.end)
                    }
                }
                var collected: [ImmichAsset] = []
                for try await items in group {
                    collected.append(contentsOf: items)
                }
                return collected
            }
            results.append(contentsOf: batchAssets)
            completed += slice.count
            onProgress?("Checked \(completed) of \(total) time \(total == 1 ? "window" : "windows") on Immich…")
        }
        return results
    }

    struct ApplyResult: Sendable, Equatable {
        var heartedInPhotos: Int
        var heartedOnImmich: Int
    }

    /// Applies selected matches strictly additively (`isFavorite = true` only, never `false`).
    func apply(
        _ plan: HeartSyncPlan,
        selectedPhotoIds: Set<String>,
        selectedImmichIds: Set<String>
    ) async throws -> ApplyResult {
        let localIds = plan.toHeartInPhotos.map(\.id).filter { selectedPhotoIds.contains($0) }
        let immichIds = plan.toHeartOnImmich.map(\.immichAssetId).filter { selectedImmichIds.contains($0) }

        if !localIds.isEmpty {
            try await library.applyFavorites(setTrue: localIds, setFalse: [])
            try? await database.writer.write { db in
                for id in localIds {
                    try db.execute(
                        sql: "UPDATE localPhotoState SET verdictValue = NULL, verdictDecidedAt = NULL WHERE assetId = ?",
                        arguments: [id]
                    )
                }
            }
        }

        if !immichIds.isEmpty {
            // Safety invariant 2: strictly additive `isFavorite: true`, chunked cleanly.
            for start in stride(from: 0, to: immichIds.count, by: 200) {
                let batch = Array(immichIds[start..<min(start + 200, immichIds.count)])
                try await client.setFavorite(ids: batch, isFavorite: true)
            }
            // Keep cached Immich asset rows in sync if present locally.
            try? await database.writer.write { db in
                for id in immichIds {
                    try db.execute(
                        sql: "UPDATE asset SET serverFavorite = 1 WHERE id = ?",
                        arguments: [id]
                    )
                }
            }
        }

        return ApplyResult(heartedInPhotos: localIds.count, heartedOnImmich: immichIds.count)
    }

    /// Lightweight best-effort bridge called after saving new hearts in Local Apple Photos mode
    /// when the user opted into `Phone → Immich` / `Both ways` heart sync.
    func mirrorLocalFavoritesToImmich(localAssets: [LocalAssetMetadata]) async throws -> Int {
        let favorites = localAssets.filter(\.isFavorite)
        guard !favorites.isEmpty else { return 0 }
        let clusters = Self.buildTimestampClusters(for: favorites)
        let immichStills = try await fetchClusters(clusters, onProgress: nil)
        let library = self.library
        let matched = await ImmichFavoriteMatcher.matchLocalFavoritesToImmich(
            localAssets: favorites,
            immichAssets: immichStills,
            resolveFilename: { id in await library.originalFilename(for: id) }
        )
        let ids = matched.toHeartOnImmich.map(\.immichAssetId)
        guard !ids.isEmpty else { return 0 }
        try await client.setFavorite(ids: ids, isFavorite: true)
        return ids.count
    }
}
