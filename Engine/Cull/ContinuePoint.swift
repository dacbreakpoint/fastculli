import Foundation

/// Where a month was left: the photo that was on screen, plus the position it had then for rows
/// saved before the photo itself was remembered.
struct SavedCursor: Sendable, Equatable {
    var photoId: String?
    var index: Int

    static let none = SavedCursor(photoId: nil, index: 0)
}

/// Which photo "Continue" opens.
///
/// The month remembers the photo, not its position: deleting photos you already passed, a photo
/// added to the month later, or previews still arriving all move every position after them, and a
/// remembered position would then open a different photo and skip the ones in between.
///
/// Continue means "the photos still left", so it lands on a photo not looked at yet:
/// 1. the remembered photo, if it is still there and not looked at;
/// 2. otherwise the first photo after it that is not looked at;
/// 3. otherwise (it was deleted, or everything after it is done) the first one not looked at;
/// 4. and with nothing left at all, the remembered photo, or the first.
enum ContinuePoint {
    static func index(in photos: [PhotoRow], saved: SavedCursor) -> Int {
        guard !photos.isEmpty else { return 0 }
        let savedId = saved.photoId ?? legacyId(in: photos, index: saved.index)
        let firstLeft = photos.firstIndex { !$0.isReviewed }

        guard let savedId, let at = photos.firstIndex(where: { $0.id == savedId }) else {
            return firstLeft ?? 0
        }
        if !photos[at].isReviewed { return at }
        if let after = photos[(at + 1)...].firstIndex(where: { !$0.isReviewed }) { return after }
        return firstLeft ?? at
    }

    static func photoId(in photos: [PhotoRow], saved: SavedCursor) -> String? {
        let at = index(in: photos, saved: saved)
        return photos.indices.contains(at) ? photos[at].id : nil
    }

    /// Rows saved before v9 only have the position. It is the best guess there is, once.
    private static func legacyId(in photos: [PhotoRow], index: Int) -> String? {
        guard index > 0 else { return nil }
        return photos[min(index, photos.count - 1)].id
    }
}
