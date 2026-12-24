import Foundation

/// One month column of the ribbon: what is on the server, what is on this phone, how much of it
/// has been looked at and hearted, and the four answers the bar has to give at a glance — is it
/// here, how far is it culled, how many hearts, can it go now.
struct RibbonColumn: Sendable, Equatable, Identifiable {
    var month: MonthKey
    /// The server count when known, otherwise what the database holds; nil when neither is known.
    var total: Int?
    var local: Int
    var reviewed: Int
    var hearted: Int
    var pending: Int
    /// Previews on this phone, in bytes.
    var bytes: Int
    /// Previews are here: the bar gets a shelf under it.
    var isLocal: Bool
    /// Only part of the month is on this phone: previews are still queued, failed, or missing.
    var isPartiallyLocal = false
    /// A download is running for this month: a dashed violet outline, the arrived part hatched.
    var isDownloading: Bool
    /// Previews are queued, or the month was asked for, and the network says not now: the
    /// outline and the hatch go grey and stand still.
    var isWaiting = false
    /// Every photo looked at and nothing left to push.
    var isDone: Bool
    /// Done and the previews have gone back.
    var isGone: Bool
    /// Part of the pick being put together: a violet ring.
    var isPicked: Bool
    /// January, or the oldest column: the year is written above the month.
    var showsYear: Bool
    /// Square root of the size against the tallest known month, never below `RibbonModel.minimumHeight`.
    var heightFraction: Double

    var id: String { month.string }

    /// Nothing in the month has been looked at here, so its hearts are the favourites Immich
    /// already held: the count over the bar is drawn quieter than hearts chosen here.
    var heartsAreImmichs: Bool { reviewed == 0 }

    /// Previews coming down, or waiting to: the bar shows what has arrived.
    var isArriving: Bool { isDownloading || isWaiting }

    /// A heart is a heart wherever it came from: the ones set here and the favourites Immich
    /// already held both draw, so the violet segment is the month's heart count as a shape.
    private var heartedKnown: Int {
        guard let total, total > 0 else { return 0 }
        return min(hearted, total)
    }

    /// Fraction of the bar that is the hearted segment, from the bottom.
    var heartedFraction: Double {
        guard let total, total > 0 else { return 0 }
        return Double(heartedKnown) / Double(total)
    }

    /// Fraction of the bar that is looked at but not hearted; sits on top of the hearted segment.
    /// A month whose hearts outnumber what has been looked at draws hearts only.
    var seenFraction: Double {
        guard let total, total > 0 else { return 0 }
        return Double(max(0, min(reviewed, total) - heartedKnown)) / Double(total)
    }

    /// Fraction of the bar that is on this phone at all.
    var localFraction: Double {
        guard let total, total > 0 else { return 0 }
        return Double(min(local, total)) / Double(total)
    }
}

/// A run of months the server holds nothing in, folded into one narrow marker so a library with
/// thirty-three photos in 1970 and the next in 1997 does not put 330 blank columns between them.
struct RibbonGap: Sendable, Equatable, Identifiable {
    /// The oldest and newest month folded away.
    var from: MonthKey
    var to: MonthKey
    var months: Int

    var id: String { "gap-\(from.string)" }

    /// What the marker says under itself: "27 yrs", "1 yr", "5 mo".
    var label: String {
        if months >= 24 { return "\(months / 12) yrs" }
        if months >= 12 { return "1 yr" }
        return "\(months) mo"
    }

    var accessibilityLabel: String {
        let span = months >= 12 ? "\(months / 12) year\(months / 12 == 1 ? "" : "s")" : "\(months) months"
        return "\(span) with no photos, \(MonthText.long(from)) to \(MonthText.long(to))"
    }
}

/// What the ribbon draws, in order: a month column, or a gap where empty months were folded.
enum RibbonItem: Sendable, Equatable, Identifiable {
    case column(RibbonColumn)
    case gap(RibbonGap)

    var id: String {
        switch self {
        case .column(let column): return column.id
        case .gap(let gap): return gap.id
        }
    }
}

/// The ribbon as numbers: one column per month from the first photo on the server to today,
/// oldest left and newest right. Pure, so every rule about which month is drawn how is a test
/// rather than a screenshot.
struct RibbonModel: Sendable, Equatable {
    /// Every month, gaps included, for lookups and counts.
    var columns: [RibbonColumn]
    /// What is drawn: the columns, with runs of empty months folded into gaps.
    var items: [RibbonItem]
    var today: MonthKey
    /// The oldest month the ribbon knows about; nil when nothing has been counted yet.
    var oldest: MonthKey?
    /// Every photo the ribbon knows about, across all its months.
    var total: Int
    /// Every heart the ribbon knows about: the app's own and the favourites Immich holds.
    var totalHearts: Int

    /// The shortest a column ever draws, so a month with no photos or no count is still a target.
    static let minimumHeight = 0.08
    /// This many known-empty months in a row fold into one gap marker; fewer draw as columns.
    static let minimumGap = 3

    init(
        today: MonthKey,
        summaries: [ScopeSummary],
        counts: [MonthCount],
        downloading: Set<MonthKey> = [],
        waiting: Set<MonthKey> = [],
        picked: [MonthKey] = []
    ) {
        self.today = today

        let summaryByMonth = Dictionary(summaries.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let countByMonth = Dictionary(counts.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let pickedMonths = Set(picked)

        // The ribbon goes back as far as anything is known about: a counted month or a Scope,
        // whichever is older. Nothing known at all is one column, today.
        let known = Set(summaryByMonth.keys).union(countByMonth.keys)
        oldest = known.min()
        let first = min(oldest ?? today, today)

        var months: [MonthKey] = []
        var cursor = first
        while cursor <= today {
            months.append(cursor)
            cursor = cursor.advanced(byMonths: 1)
        }

        struct Raw {
            var month: MonthKey
            var total: Int?
            var summary: ScopeSummary?
        }
        let raw = months.map { month in
            let summary = summaryByMonth[month]
            // The Scope's server count first, unless it says 0 for a month whose photos are
            // right here in the database: a count that was written wrongly must not draw a
            // month of 632 as empty.
            let total: Int? = {
                if let summary, let serverCount = summary.serverCount,
                   serverCount > 0 || summary.assetCount == 0 { return serverCount }
                if let summary, summary.assetCount > 0 { return summary.assetCount }
                if let count = countByMonth[month] { return count.serverCount }
                return nil
            }()
            return Raw(month: month, total: total, summary: summary)
        }

        let reference = Self.referenceHeight(raw.compactMap(\.total))
        columns = raw.map { item in
            let fraction: Double
            if let total = item.total, reference > 0 {
                fraction = Self.heightFraction(total: total, reference: reference)
            } else {
                fraction = Self.minimumHeight
            }
            let summary = item.summary
            // A month the app has walked knows its own hearts; any other month takes the
            // server's count of favourites from the cache, so it draws them before it is opened.
            let hearted: Int = {
                if let summary, summary.assetCount > 0 { return summary.favouriteCount }
                return countByMonth[item.month]?.favouriteCount ?? summary?.favouriteCount ?? 0
            }()
            return RibbonColumn(
                month: item.month,
                total: item.total,
                local: summary?.localCount ?? 0,
                reviewed: summary?.reviewedCount ?? 0,
                hearted: hearted,
                pending: summary?.pendingCount ?? 0,
                bytes: summary?.bytes ?? 0,
                isLocal: (summary?.localCount ?? 0) > 0,
                isPartiallyLocal: summary?.isPartiallyLocal ?? false,
                isDownloading: downloading.contains(item.month),
                isWaiting: waiting.contains(item.month) && !downloading.contains(item.month),
                isDone: summary?.isDone ?? false,
                isGone: summary?.isGone ?? false,
                isPicked: pickedMonths.contains(item.month),
                showsYear: item.month.month == 1 || item.month == first,
                heightFraction: fraction
            )
        }
        total = raw.compactMap(\.total).reduce(0, +)
        totalHearts = columns.reduce(0) { $0 + $1.hearted }
        items = Self.fold(columns)
        // The first month after a gap says its year, since the January before it is folded away.
        for index in items.indices {
            guard index > 0, case .gap = items[index - 1], case .column(var column) = items[index] else { continue }
            column.showsYear = true
            items[index] = .column(column)
            if let position = columns.firstIndex(where: { $0.month == column.month }) { columns[position].showsYear = true }
        }
    }

    /// The month heights are measured against the tallest known month, so no two months of
    /// different sizes ever draw the same. A percentile was tried instead and clamped the
    /// biggest tenth of the library — a real phone's last two years — to one height.
    static func referenceHeight(_ totals: [Int]) -> Int {
        totals.max() ?? 0
    }

    /// Square root against the reference: a month a quarter the size of the tallest draws at
    /// half height, and a month of a hundred still shows against one of three thousand.
    static func heightFraction(total: Int, reference: Int) -> Double {
        guard total > 0, reference > 0 else { return minimumHeight }
        return min(1, max(minimumHeight, (Double(total) / Double(reference)).squareRoot()))
    }

    /// Runs of `minimumGap` or more months the server is known to hold nothing in become one
    /// gap. A month with an unknown count, previews here, or a place in the pick never folds.
    private static func fold(_ columns: [RibbonColumn]) -> [RibbonItem] {
        var items: [RibbonItem] = []
        var run: [RibbonColumn] = []
        func flush() {
            if run.count >= minimumGap, let first = run.first, let last = run.last {
                items.append(.gap(RibbonGap(from: first.month, to: last.month, months: run.count)))
            } else {
                items.append(contentsOf: run.map { .column($0) })
            }
            run.removeAll()
        }
        for column in columns {
            let empty = column.total == 0 && !column.isLocal && !column.isArriving && !column.isPicked
            if empty {
                run.append(column)
            } else {
                flush()
                items.append(.column(column))
            }
        }
        flush()
        return items
    }

    // MARK: - Lookups

    func column(for month: MonthKey) -> RibbonColumn? {
        columns.first { $0.month == month }
    }

    func index(of month: MonthKey) -> Int? {
        columns.firstIndex { $0.month == month }
    }
}
