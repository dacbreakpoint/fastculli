import Foundation

/// The month's piles: all, not looked at, hearted, passed and (Local) marked for deletion. The
/// filter also decides the order the viewer is handed.
enum GridFilter: String, Sendable, CaseIterable, Identifiable {
    case all
    case unreviewed
    case favourites
    case passed
    case toDelete

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .unreviewed: return "Unreviewed"
        case .favourites: return "Favourites"
        case .passed: return "Passed"
        case .toDelete: return "To delete"
        }
    }

    func matches(_ photo: PhotoRow) -> Bool {
        switch self {
        case .all: return true
        case .unreviewed: return !photo.isReviewed
        case .favourites: return photo.isFavourite
        case .passed: return MonthOverview.group(of: photo) == .passed
        case .toDelete: return photo.flaggedForDeletion
        }
    }

    static func filters(for source: PhotoSource) -> [GridFilter] {
        source.allowsDeletion
            ? [.all, .unreviewed, .favourites, .passed, .toDelete]
            : [.all, .unreviewed, .favourites, .passed]
    }
}

struct DaySection: Sendable, Equatable, Identifiable {
    var day: Date
    var photos: [PhotoRow]

    var id: Date { day }
}

struct MonthSection: Sendable, Equatable, Identifiable {
    var month: MonthKey
    var days: [DaySection]
    /// Counts are of the whole month, not of the filtered slice: "120/340 reviewed · 41 ♥".
    var totalCount: Int
    var reviewedCount: Int
    var favouriteCount: Int

    var id: String { month.string }
    var photos: [PhotoRow] { days.flatMap(\.photos) }

    var headerDetail: String {
        "\(reviewedCount)/\(totalCount) reviewed · \(favouriteCount) ♥"
    }
}

/// Pure grouping: months newest first, days and photos inside a month oldest first.
///
/// The newest month is at the top because that is what you came for; inside a month the order is
/// chronological because that is how a trip reads and how the viewer should walk it. Tapping a
/// thumbnail hands the viewer exactly this order, filter and all.
enum GridGrouping {
    static func sections(from photos: [PhotoRow], filter: GridFilter) -> [MonthSection] {
        let byMonth = Dictionary(grouping: photos, by: \.scopeMonth)

        return byMonth.keys
            .compactMap(MonthKey.init)
            .sorted(by: >)
            .compactMap { month -> MonthSection? in
                let all = byMonth[month.string] ?? []
                let visible = all.filter(filter.matches).sorted {
                    ($0.fileCreatedAt, $0.id) < ($1.fileCreatedAt, $1.id)
                }
                guard !visible.isEmpty else { return nil }

                let byDay = Dictionary(grouping: visible, by: \.localDay)
                let days = byDay.keys.sorted().map { day in
                    DaySection(day: day, photos: byDay[day] ?? [])
                }

                return MonthSection(
                    month: month,
                    days: days,
                    totalCount: all.count,
                    reviewedCount: all.count(where: \.isReviewed),
                    favouriteCount: all.count(where: \.isFavourite)
                )
            }
    }

    /// The flat, ordered list the viewer walks — the same order the Grid draws.
    static func order(from sections: [MonthSection]) -> [PhotoRow] {
        sections.flatMap(\.photos)
    }

    /// What a month still coming down can be culled on already: the photos that have arrived and
    /// are not looked at yet, in the order the Grid draws them. Nothing on its way is in it, so
    /// the viewer never meets a square it cannot show.
    static func arrivedToCull(_ photos: [PhotoRow]) -> [PhotoRow] {
        order(from: sections(from: photos.filter(\.isLocal), filter: .unreviewed))
    }

    /// Column counts the device allows: 2–8 on iPhone, 3–12 on iPad.
    static func columnRange(regularWidth: Bool) -> ClosedRange<Int> {
        regularWidth ? 3...12 : 2...8
    }

    static func clampColumns(_ columns: Int, regularWidth: Bool) -> Int {
        let range = columnRange(regularWidth: regularWidth)
        return min(max(columns, range.lowerBound), range.upperBound)
    }
}

/// The months the Grid's strip offers: the one on screen and its neighbours, not every month the
/// library ever had. One old photo from 1998 would otherwise stretch the strip over decades of
/// months nobody is going to hop to from here; Home's ribbon is where the whole library lives.
enum MonthNeighbours {
    /// Up to `each` months on either side of `month`, from `months` (oldest first). When one side
    /// runs out the other may give more, so the strip keeps its length near either end.
    static func around<Element>(
        _ month: MonthKey,
        in months: [Element],
        each: Int = 6,
        key: (Element) -> MonthKey
    ) -> [Element] {
        guard let at = months.firstIndex(where: { key($0) == month }) else {
            return Array(months.suffix(each * 2 + 1))
        }
        let before = min(at, max(each, each * 2 - (months.count - 1 - at)))
        let after = min(months.count - 1 - at, each * 2 - before)
        return Array(months[(at - before)...(at + after)])
    }
}
