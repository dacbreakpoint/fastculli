import CoreGraphics

/// Which key the viewer saw (iPad, ticket 08).
enum CullingKey: Sendable, Equatable {
    case space
    case rightArrow
    case leftArrow
    case f
    case d
    case delete
    case z
    case zero
}

/// A button on a Rails overlay: the three things the zones do, plus Keep (heart and move on) as a
/// button of its own, and Delete in Local mode.
enum RailButton: Sendable, Equatable, CaseIterable {
    case favouriteAndNext
    case toggleFavourite
    case next
    case back
    case flagForDeletion
}

/// Anything a culling method can be handed.
enum CullingInput: Sendable, Equatable {
    case tap(point: CGPoint, size: CGSize)
    case doubleTap
    /// Swipe right, or a hold on the undo zone: step back without changing anything.
    case swipeRight
    /// Swipe left: the same as `next`, so the library can be flicked through like Photos.
    case swipeLeft
    /// Swipe up in Local culling: toss the photo away, flagged for deletion, and move on.
    case swipeUp
    case longPressBadge
    case rail(RailButton)
    case key(CullingKey)
}

struct CullingContext: Sendable, Equatable {
    /// "Mirror zones" — the left-handed setting.
    var mirrored: Bool
    /// Zone hit-testing is off while the photo is zoomed.
    var zoomed: Bool
    /// True only for Local iOS Photos sessions; Immich sessions never allow deletion.
    var allowsDeletion: Bool

    init(mirrored: Bool = false, zoomed: Bool = false, allowsDeletion: Bool = false) {
        self.mirrored = mirrored
        self.zoomed = zoomed
        self.allowsDeletion = allowsDeletion
    }
}

/// A pluggable input scheme. One method: map an input event to a culling action.
///
/// The overlay each method draws lives in the App layer (`CullingOverlay`), because the Engine
/// must not import SwiftUI. Adding a method means adding a case there and a type here — the
/// viewer and the reducer do not change.
protocol CullingMethod: Sendable {
    var kind: CullingMethodKind { get }
    func action(for input: CullingInput, context: CullingContext) -> CullingAction?
}

extension CullingMethod {
    /// Shared by every method: the deliberate un-favourite, zoom, deletion (when allowed), and the keyboard.
    func commonAction(for input: CullingInput, context: CullingContext) -> CullingAction? {
        switch input {
        case .longPressBadge:
            return .toggleFavourite
        case .doubleTap:
            return .setZoom(!context.zoomed)
        case .swipeRight:
            // Zoomed in, a drag is panning the photo, not paging the month.
            return context.zoomed ? nil : .back
        case .swipeLeft:
            return context.zoomed ? nil : .next
        case .swipeUp:
            return context.allowsDeletion && !context.zoomed ? .flagForDeletionAndNext : nil
        case .key(let key):
            switch key {
            case .space, .rightArrow: return .next
            case .leftArrow: return .back
            case .f: return .favouriteAndNext
            case .d, .delete: return context.allowsDeletion ? .flagForDeletionAndNext : nil
            case .z: return .undo
            case .zero: return .setZoom(false)
            }
        case .tap, .rail:
            return nil
        }
    }
}

/// Thumb taps: the whole right half is next, top-left hearts or un-hearts where you stand,
/// bottom-left steps back. Mirrorable.
struct ZonesMethod: CullingMethod {
    let kind = CullingMethodKind.zones

    func action(for input: CullingInput, context: CullingContext) -> CullingAction? {
        if case .tap(let point, let size) = input {
            // Zoomed in, the zones are off so checking sharpness cannot advance the photo.
            guard !context.zoomed else { return nil }
            return ZoneGeometry.action(for: ZoneGeometry.zone(at: point, in: size, mirrored: context.mirrored))
        }
        return commonAction(for: input, context: context)
    }
}

enum CullingMethodFactory {
    static func make(_ kind: CullingMethodKind) -> any CullingMethod {
        switch kind {
        case .zones: return ZonesMethod()
        case .rails: return RailsMethod()
        }
    }

    /// Zones on a compact width (iPhone), Rails on a regular width in landscape (iPad on a couch).
    static func defaultKind(regularWidth: Bool, landscape: Bool) -> CullingMethodKind {
        regularWidth && landscape ? .rails : .zones
    }
}
