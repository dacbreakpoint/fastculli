import CoreGraphics
import Foundation

/// Long-press a thumbnail, keep the finger down and slide: every photo between the first one and
/// the one under the finger joins the selection, the way Photos does it.
///
/// Starting on a photo that is already selected takes photos out instead of adding them. Sliding
/// back shrinks the range again, and photos outside it go back to how they were before the drag.
struct DragSelection: Sendable, Equatable {
    /// Where the finger came down, as a position in the Grid's order.
    let anchor: Int
    /// True when the drag adds photos, false when it takes them out.
    let adding: Bool
    /// The selection as it was when the finger came down.
    let before: Set<String>

    init(anchorId: String, order: [String], selected: Set<String>) {
        // A photo the grid no longer shows anchors nothing: -1 is outside every range.
        anchor = order.firstIndex(of: anchorId) ?? -1
        adding = !selected.contains(anchorId)
        before = selected
    }

    /// The selection with the finger over `currentId`. An id the Grid does not show leaves the
    /// range at the anchor alone.
    func selection(over currentId: String?, order: [String]) -> Set<String> {
        guard order.indices.contains(anchor) else { return before }
        let current = currentId.flatMap { order.firstIndex(of: $0) } ?? anchor
        let range = min(anchor, current)...max(anchor, current)
        let touched = Set(order[range])
        return adding ? before.union(touched) : before.subtracting(touched)
    }
}

/// Which photo is under a finger in a grid: only photos the grid shows now, and the one whose
/// cell holds the point. A frame left behind by a photo that has gone (a filter, Keep, another
/// month) must never win.
enum PhotoHit {
    static func id(at point: CGPoint, frames: [String: CGRect], order: [String]) -> String? {
        order.first { frames[$0]?.contains(point) == true }
    }
}
