import Foundation
import GRDB

/// Fills the `monthCount` cache for every month from the oldest photo on the server to today,
/// so the ribbon can draw the whole library to scale, and fills in the server count of any
/// picked month that has never been counted. Downloads nothing and enumerates nothing.
///
/// The library is counted in two requests: `GET /api/timeline/buckets` once for every month's
/// size and once more with `isFavorite=true` for its hearts. That endpoint is internal to
/// Immich, so a server that answers it with an error is counted the old way instead, one
/// `search/statistics` request per month plus one `search/metadata` row for the oldest month.
///
/// Counting is cheap but not free, so it runs at most once a day and never while offline.
struct MonthCounter: Sendable {
    let client: ImmichClient
    let repository: Repository
    let dateSource: DateSource

    /// A count younger than this is trusted as is.
    static let maxAge: TimeInterval = 24 * 60 * 60

    struct Report: Sendable, Equatable {
        /// Months whose cache row was written on this run, newest first.
        var counted: [MonthKey] = []
        /// Scopes whose `serverCount` was filled in on this run.
        var scopesFilled: [MonthKey] = []
        var skippedOffline = false
        /// The month of the oldest photo on the server; nil when the server holds nothing.
        var oldest: MonthKey?
        /// Every photo the cache knows about, across all counted months.
        var total = 0
        /// The two-request path was used; false means the server made us count month by month.
        var usedBuckets = false
    }

    // MARK: - Running

    /// Count what needs counting. `online` is the caller's reachability answer: an offline
    /// device asks the server nothing and keeps whatever it has.
    @discardableResult
    func run(online: Bool) async throws -> Report {
        var report = Report()
        guard online else {
            report.skippedOffline = true
            try await fillTotals(&report, oldest: nil)
            return report
        }

        if try await needsCounting() {
            do {
                try await countWithBuckets(&report)
            } catch let error as ImmichError where error.isTransport {
                throw error
            } catch let error as ImmichError {
                // The server has no timeline buckets for us, or answered something we cannot
                // read: count the slow way and say so once.
                await repository.log(
                    .warn,
                    "Counting month by month, the server did not answer the timeline call: \(error.errorDescription ?? "\(error)")"
                )
                try await countMonthByMonth(&report)
            }
        }

        try await fillScopesWithoutCount(&report)
        try await fillTotals(&report, oldest: report.oldest)
        return report
    }

    /// Something is missing or older than a day: no rows at all, a month between the oldest row
    /// and today without a row (a new month has started), or any row past its day.
    private func needsCounting() async throws -> Bool {
        let rows = try await repository.monthCounts()
        guard let oldest = rows.map(\.key).min() else { return true }
        return try await !staleMonths(oldest: oldest).isEmpty
    }

    // MARK: - The two-request path

    private func countWithBuckets(_ report: inout Report) async throws {
        let sizes = try await client.timelineBuckets(favouritesOnly: false)
        let hearts = try await client.timelineBuckets(favouritesOnly: true)
        report.usedBuckets = true

        var sizeByMonth: [MonthKey: Int] = [:]
        for bucket in sizes { if let month = bucket.month { sizeByMonth[month, default: 0] += bucket.count } }
        var heartByMonth: [MonthKey: Int] = [:]
        for bucket in hearts { if let month = bucket.month { heartByMonth[month, default: 0] += bucket.count } }

        guard let oldest = sizeByMonth.keys.min() else { return }
        let today = dateSource.currentMonth
        let now = dateSource.now()

        var rows: [MonthCount] = []
        var cursor = today
        while cursor >= min(oldest, today) {
            rows.append(MonthCount(
                month: cursor,
                serverCount: sizeByMonth[cursor] ?? 0,
                favouriteCount: heartByMonth[cursor] ?? 0,
                countedAt: now
            ))
            cursor = cursor.advanced(byMonths: -1)
        }
        try await repository.saveMonthCounts(rows)
        report.counted = rows.map(\.key)
        report.oldest = oldest
    }

    // MARK: - The month-by-month path

    private func countMonthByMonth(_ report: inout Report) async throws {
        guard let oldest = try await oldestMonth() else { return }
        report.oldest = oldest
        for month in try await staleMonths(oldest: oldest) {
            let total = try await count(month)
            // Rows are saved one by one, so the ribbon fills in as the run goes.
            try await repository.saveMonthCount(
                MonthCount(month: month, serverCount: total, countedAt: dateSource.now())
            )
            report.counted.append(month)
        }
    }

    /// One row, oldest first: which month the library starts in.
    func oldestMonth() async throws -> MonthKey? {
        var filter = SearchRequest.everyStill
        let asset: ImmichAsset?
        do {
            asset = try await client.oldestAsset(filter: filter)
        } catch let error as ImmichError {
            // The same allowance the enumerator makes: a server that rejects the visibility value
            // is asked again without it rather than leaving the library uncounted.
            guard case .http(let status, _, _) = error, status == 400, filter.visibility != nil else { throw error }
            filter.visibility = nil
            asset = try await client.oldestAsset(filter: filter)
        }
        return asset.map { MonthKey(utcOf: $0.fileCreatedAt) }
    }

    /// The months from `oldest` to today whose cache row is missing or older than a day, newest
    /// first: the ribbon fills from the end the user is looking at.
    func staleMonths(oldest: MonthKey) async throws -> [MonthKey] {
        let today = dateSource.currentMonth
        guard oldest <= today else { return [] }
        let cutoff = dateSource.now().addingTimeInterval(-Self.maxAge)
        let cached = Dictionary(uniqueKeysWithValues: try await repository.monthCounts().map { ($0.key, $0) })

        var months: [MonthKey] = []
        var cursor = today
        while cursor >= oldest {
            if let row = cached[cursor] {
                if row.countedAt < cutoff { months.append(cursor) }
            } else {
                months.append(cursor)
            }
            cursor = cursor.advanced(byMonths: -1)
        }
        return months
    }

    // MARK: - Picked months

    /// Picked months nobody has counted yet. Without this the panel would say "Counting…" until
    /// an automatic sync happened to run. The cache row answers when it can; otherwise one
    /// statistics request does.
    private func fillScopesWithoutCount(_ report: inout Report) async throws {
        let scopes = try await repository.scopes().filter { $0.serverCount == nil }.map(\.key).sorted(by: >)
        guard !scopes.isEmpty else { return }
        let cached = Dictionary(uniqueKeysWithValues: try await repository.monthCounts().map { ($0.key, $0) })
        for month in scopes {
            let total: Int
            if let row = cached[month] {
                total = row.serverCount
            } else {
                total = try await count(month)
            }
            try await repository.database.writer.write { db in
                if var scope = try Scope.fetchOne(db, key: month.string) {
                    scope.serverCount = total
                    try scope.update(db)
                }
            }
            report.scopesFilled.append(month)
        }
    }

    /// The eyebrow's two numbers, read back from the cache so they include what earlier runs
    /// counted: where the library starts and how many photos it holds.
    private func fillTotals(_ report: inout Report, oldest: MonthKey?) async throws {
        let rows = try await repository.monthCounts()
        report.oldest = oldest ?? rows.map(\.key).min()
        report.total = rows.reduce(0) { $0 + $1.serverCount }
    }

    private func count(_ month: MonthKey) async throws -> Int {
        var filter = SearchRequest.monthFilter(month)
        do {
            return try await client.searchStatistics(filter: filter)
        } catch let error as ImmichError {
            // The enumerator makes the same allowance: a server that rejects the visibility
            // value gets asked without it rather than leaving the month uncounted.
            guard case .http(let status, _, _) = error, status == 400, filter.visibility != nil else { throw error }
            filter.visibility = nil
            return try await client.searchStatistics(filter: filter)
        }
    }
}
