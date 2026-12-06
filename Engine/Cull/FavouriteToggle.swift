import Foundation

/// The one table for "the heart was pressed on this photo without moving anywhere".
///
/// The viewer and the Grid both read it, so removing a favourite means exactly the same thing in
/// both places. Pressing it on a decision you just made takes that decision back rather than
/// stacking another one on top of it, which is what makes an accidental heart cheap to fix.
///
/// It can only ever ask for a Verdict or for no Verdict, so the safety rule holds by construction:
/// an `isFavorite: false` can only leave the device for an id this returned `.set(.notFavourite)`
/// for.
enum FavouriteToggle {
    enum Outcome: Sendable, Equatable {
        /// Write this Verdict.
        case set(VerdictValue)
        /// Drop the Verdict; the photo goes back to whatever the server says.
        case clear
    }

    static func outcome(verdict: VerdictValue?, serverFavourite: Bool) -> Outcome {
        switch verdict {
        case .favourite, .notFavourite:
            return .clear
        case nil:
            return .set(serverFavourite ? .notFavourite : .favourite)
        }
    }
}
