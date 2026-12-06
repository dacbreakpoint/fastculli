import SwiftUI

/// How one photo's heart is drawn, everywhere it is drawn.
///
/// A heart and a heart with a line through it read as the same shape at thumbnail size, so a
/// removed favourite gets a different shape as well as a different colour: a minus in a circle,
/// which cannot be mistaken for a heart at any size.
struct FavouriteLook {
    var symbol: String
    var colour: Color
    var title: String
    /// `server`, `pending`, `conflict`, or `delete` (Local mode only), which is also the
    /// accessibility identifier suffix.
    var state: String

    /// Kept for the screens that named it before the Theme existed.
    static let gold = Theme.gold

    /// Nil when there is nothing to say: a plain photo nobody has decided about.
    init?(photo: PhotoRow) {
        if photo.flaggedForDeletion {
            state = "delete"
            symbol = "trash.fill"
            colour = Theme.conflict
            title = "Marked for deletion"
            return
        }

        let removed = photo.verdictValue == .notFavourite
        guard photo.isFavourite || removed else { return nil }

        state = photo.isConflicted ? "conflict" : (photo.isPendingFavourite ? "pending" : "server")
        symbol = removed ? "minus.circle.fill" : "heart.fill"

        let pendingNote = photo.source == .local ? "not saved to Photos yet" : "not pushed yet"
        if photo.isConflicted {
            colour = Theme.conflict
            title = removed ? "Heart removed · conflict" : "Favourite · conflict"
        } else if removed {
            colour = Theme.removed
            title = "Heart removed · \(pendingNote)"
        } else if photo.isPendingFavourite {
            colour = Theme.violet
            title = "Favourite · \(pendingNote)"
        } else {
            colour = Theme.gold
            title = "Favourite"
        }
    }
}
