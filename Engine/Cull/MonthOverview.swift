import Foundation

/// The three piles a month's photos fall into once you have been through some of it.
///
/// Every photo is in exactly one pile, which is what makes the counts add up to the month and the
/// overview worth looking at: what is left, what you kept, and what you have already passed on.
enum MonthGroup: String, Sendable, CaseIterable, Identifiable {
    case toLookAt
    case hearted
    case passed
    case toDelete

    var id: String { rawValue }

    var title: String {
        switch self {
        case .toLookAt: return "To look at"
        case .hearted: return "Hearted"
        case .passed: return "Passed"
        case .toDelete: return "To delete"
        }
    }

    var symbol: String {
        switch self {
        case .toLookAt: return "circle.dotted"
        case .hearted: return "heart.fill"
        case .passed: return "checkmark.circle"
        case .toDelete: return "trash"
        }
    }

    var emptyText: String {
        switch self {
        case .toLookAt: return "Nothing left to look at in this month."
        case .hearted: return "No hearts in this month yet."
        case .passed: return "Nothing passed on yet."
        case .toDelete: return "Nothing marked for deletion in this month."
        }
    }

    /// Which piles a source shows: Immich has the three classic piles; Local adds "To delete".
    static func groups(for source: PhotoSource) -> [MonthGroup] {
        source.allowsDeletion ? [.toLookAt, .hearted, .passed, .toDelete] : [.toLookAt, .hearted, .passed]
    }
}

/// One month, split into its piles, in the order the viewer walks.
struct MonthOverview: Sendable, Equatable {
    var photos: [PhotoRow]

    /// A photo flagged for deletion goes in `.toDelete`; otherwise an unreviewed photo is still
    /// to do, and a reviewed one is either hearted or passed.
    static func group(of photo: PhotoRow) -> MonthGroup {
        if photo.flaggedForDeletion { return .toDelete }
        guard photo.isReviewed else { return .toLookAt }
        return photo.isFavourite ? .hearted : .passed
    }

    func photos(in group: MonthGroup) -> [PhotoRow] {
        photos.filter { Self.group(of: $0) == group }
    }

    func count(in group: MonthGroup) -> Int {
        photos.count { Self.group(of: $0) == group }
    }

    var total: Int { photos.count }
    var reviewed: Int { photos.count(where: \.isReviewed) }
    var hearted: Int { count(in: .hearted) }
    var toDelete: Int { count(in: .toDelete) }
    var isFinished: Bool { total > 0 && reviewed == total }

    /// 0…1, for the progress bar. An empty month is finished, not stuck at zero.
    var progress: Double {
        guard total > 0 else { return 1 }
        return Double(reviewed) / Double(total)
    }

    var percent: Int { Int((progress * 100).rounded()) }

    /// The pile worth opening first: whatever is left, or the hearts once you are through.
    var suggestedGroup: MonthGroup {
        count(in: .toLookAt) > 0 ? .toLookAt : (hearted > 0 ? .hearted : .passed)
    }
}
