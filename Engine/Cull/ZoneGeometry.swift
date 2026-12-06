import CoreGraphics

/// A screen region bound to a culling action. Proportional to the view, so it scales from an
/// iPhone to an iPad without changing.
///
/// Three zones: the whole right half moves you on, and the left half is split into a heart at the
/// top and a step back at the bottom. The right thumb drives the pace with one tall target it
/// cannot miss; deciding is a separate tap on the other side, so a keeper is heart, then next, and
/// comparing two photos is `back`, look, `toggle`: taps in fixed places, none of which depends on
/// what you did before.
enum CullZone: Sendable, Equatable, CaseIterable {
    /// Top-left (top-right when mirrored): heart or un-heart the photo you are looking at and
    /// stay on it.
    case toggle
    /// Bottom-left (bottom-right when mirrored): the previous photo, deciding nothing.
    case back
    /// The whole right half (left half when mirrored): the next photo, deciding nothing.
    case next
}

enum ZoneGeometry {
    /// Which zone a point falls in. Mirroring swaps left and right for a left-handed grip.
    static func zone(at point: CGPoint, in size: CGSize, mirrored: Bool) -> CullZone {
        guard size.width > 0, size.height > 0 else { return .next }
        let x = mirrored ? size.width - point.x : point.x
        guard x < size.width / 2 else { return .next }
        return point.y < size.height / 2 ? .toggle : .back
    }

    /// The rectangle a zone occupies, for drawing the guide.
    static func rect(for zone: CullZone, in size: CGSize, mirrored: Bool) -> CGRect {
        let halfWidth = size.width / 2
        let halfHeight = size.height / 2
        let rect: CGRect
        switch zone {
        case .toggle:
            rect = CGRect(x: 0, y: 0, width: halfWidth, height: halfHeight)
        case .back:
            rect = CGRect(x: 0, y: halfHeight, width: halfWidth, height: halfHeight)
        case .next:
            rect = CGRect(x: halfWidth, y: 0, width: halfWidth, height: size.height)
        }
        guard mirrored else { return rect }
        return CGRect(x: size.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

    static func action(for zone: CullZone) -> CullingAction {
        switch zone {
        case .toggle: return .toggleFavourite
        case .back: return .back
        case .next: return .next
        }
    }
}
