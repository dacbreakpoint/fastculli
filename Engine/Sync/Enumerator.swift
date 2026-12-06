import Foundation
import GRDB

/// Fills a Scope with Asset metadata from the server, month by month.
/// Downloads nothing.
struct Enumerator: Sendable {
    let client: ImmichClient
    let database: AppDatabase
    let repository: Repository
    let dateSource: DateSource
    /// Immich's maximum page size. Never changed mid-pagination: the cursor is an encoded offset.
    var pageSize: Int = 1000

    struct Result: Sendable, Equatable {
        var month: MonthKey
        var serverCount: Int
        var seen: Int
        var added: Int
        var updated: Int
        var markedMissing: Int
        var pages: Int
    }

    // MARK: - Enumeration

    /// Count the month, then walk every page of it. `updatedAfter` turns this into a re-check.
    @discardableResult
    func enumerate(_ month: MonthKey, updatedAfter: Date? = nil, runId: Int64? = nil) async throws -> Result {
        var filter = SearchRequest.monthFilter(month, updatedAfter: updatedAfter)
        // The count is always the whole month. A re-check walks only what changed, and counting
        // that instead wrote "0 photos" onto a month of 632, which drew it empty on the ribbon.
        let serverCount: Int
        if updatedAfter == nil {
            serverCount = try await countWithFallback(&filter, month: month, runId: runId)
        } else {
            var whole = SearchRequest.monthFilter(month)
            serverCount = try await countWithFallback(&whole, month: month, runId: runId)
            if whole.visibility == nil { filter.visibility = nil }
        }

        var cursor: String?
        var pages = 0
        var seenIds: [String] = []
        var added = 0
        var updated = 0
        let now = dateSource.now()

        repeat {
            let page = try await client.searchMetadata(filter: filter, size: pageSize, cursor: cursor)
            pages += 1
            let assets = page.items.filter { isTimelineStill($0) }

            let counts = try await database.writer.write { db -> (Int, Int) in
                var addedHere = 0
                var updatedHere = 0
                for item in assets {
                    if try upsert(item, month: month, now: now, db: db) {
                        addedHere += 1
                    } else {
                        updatedHere += 1
                    }
                }
                return (addedHere, updatedHere)
            }
            added += counts.0
            updated += counts.1
            seenIds.append(contentsOf: assets.map(\.id))
            cursor = page.nextCursor
            // A server that never stops handing out cursors must not spin us forever.
            if pages > 10_000 { break }
        } while cursor != nil

        // A re-check only sees what changed, so it must not conclude everything else is gone.
        let markedMissing = updatedAfter == nil
            ? try await markMissing(month: month, seen: Set(seenIds), now: now)
            : 0

        try await database.writer.write { db in
            if var scope = try Scope.fetchOne(db, key: month.string) {
                scope.serverCount = serverCount
                scope.enumeratedAt = now
                try scope.update(db)
            }
        }

        return Result(
            month: month,
            serverCount: serverCount,
            seen: seenIds.count,
            added: added,
            updated: updated,
            markedMissing: markedMissing,
            pages: pages
        )
    }

    /// Count first so the estimate exists before a single byte moves.
    private func countWithFallback(
        _ filter: inout SearchRequest.Filter,
        month: MonthKey,
        runId: Int64?
    ) async throws -> Int {
        do {
            return try await client.searchStatistics(filter: filter)
        } catch let error as ImmichError {
            guard case .http(let status, _, _) = error, status == 400, filter.visibility != nil else { throw error }
            // The server did not like the visibility value. Drop it and exclude archived assets
            // locally instead of failing the whole sync over a spelling.
            filter.visibility = nil
            await repository.log(
                .warn,
                "\(month.string): the server rejected the visibility filter, falling back to filtering archived assets locally",
                runId: runId
            )
            return try await client.searchStatistics(filter: filter)
        }
    }

    private func isTimelineStill(_ item: ImmichAsset) -> Bool {
        guard item.type == SearchRequest.stillType else { return false }
        if item.isArchived == true { return false }
        if let visibility = item.visibility,
           visibility.caseInsensitiveCompare(SearchRequest.timelineVisibility) != .orderedSame {
            return false
        }
        return true
    }

    /// Returns true when the Asset is new.
    private func upsert(_ item: ImmichAsset, month: MonthKey, now: Date, db: Database) throws -> Bool {
        let existing = try Asset.fetchOne(db, key: item.id)
        let hasVerdict = try Verdict.fetchOne(db, key: item.id) != nil

        var asset = existing ?? Asset(
            id: item.id,
            scopeMonth: month.string,
            fileCreatedAt: item.fileCreatedAt,
            localDateTime: item.localDateTime,
            width: item.width ?? 0,
            height: item.height ?? 0,
            thumbhash: item.thumbhash,
            checksum: item.checksum,
            serverFavorite: item.isFavorite,
            favoriteAtSync: nil,
            updatedAt: item.updatedAt,
            missingSince: nil,
            reviewedAt: nil,
            deviceAssetId: item.deviceAssetId
        )

        asset.scopeMonth = month.string
        asset.fileCreatedAt = item.fileCreatedAt
        asset.localDateTime = item.localDateTime
        asset.width = item.width ?? asset.width
        asset.height = item.height ?? asset.height
        asset.thumbhash = item.thumbhash ?? asset.thumbhash
        asset.checksum = item.checksum ?? asset.checksum
        asset.deviceAssetId = item.deviceAssetId ?? asset.deviceAssetId
        asset.updatedAt = item.updatedAt
        asset.missingSince = nil
        // A Verdict freezes both flags: once the user has decided, a background read must not
        // move the ground the push measures a conflict against. Push re-reads the server itself.
        if !hasVerdict {
            asset.serverFavorite = item.isFavorite
            if asset.favoriteAtSync != nil {
                asset.favoriteAtSync = item.isFavorite
            }
        }

        try asset.save(db)
        return existing == nil
    }

    /// Assets that stopped appearing are marked, never deleted: the Verdict and the log stay.
    private func markMissing(month: MonthKey, seen: Set<String>, now: Date) async throws -> Int {
        try await database.writer.write { db in
            let local = try Asset.filter(Column("scopeMonth") == month.string).fetchAll(db)
            var marked = 0
            for var asset in local where !seen.contains(asset.id) {
                guard asset.missingSince == nil else { continue }
                asset.missingSince = now
                try asset.update(db)
                marked += 1
            }
            return marked
        }
    }
}
