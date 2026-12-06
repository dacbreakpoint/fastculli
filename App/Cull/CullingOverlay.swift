import SwiftUI

/// The visible half of a culling method. The Engine maps input to actions; this draws whatever
/// that method needs and feeds it taps. Adding a method means adding a case here.
struct CullingOverlay: View {
    let session: CullSession
    let size: CGSize
    let zoomed: Bool

    var body: some View {
        switch session.methodKind {
        case .zones:
            ZonesOverlay(session: session, size: size, zoomed: zoomed)
        case .rails:
            RailsOverlay(session: session, size: size, zoomed: zoomed)
        }
    }
}

/// Proportional, mirrorable tap zones: the right half and two left quarters, invisible while
/// culling. The guide that names them is `CullCoach`, drawn over the first photo of a Session.
struct ZonesOverlay: View {
    let session: CullSession
    let size: CGSize
    let zoomed: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture()
                        .onEnded { value in
                            session.handle(.tap(point: value.location, size: size))
                        }
                )
                .accessibilityHidden(true)

            // Accessibility and UI-test handles for the zones, laid out proportionally.
            ForEach(Array(CullZone.allCases.enumerated()), id: \.offset) { _, zone in
                let rect = ZoneGeometry.rect(for: zone, in: size, mirrored: session.context.mirrored)
                Color.clear
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                    .accessibilityElement()
                    .accessibilityLabel(label(zone))
                    .accessibilityIdentifier("cull.zone.\(identifier(zone))")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { session.handle(.tap(point: CGPoint(x: rect.midX, y: rect.midY), size: size)) }
            }
        }
        .allowsHitTesting(!zoomed)
    }

    private func identifier(_ zone: CullZone) -> String {
        switch zone {
        case .toggle: return "toggle"
        case .back: return "back"
        case .next: return "next"
        }
    }

    private func label(_ zone: CullZone) -> String {
        switch zone {
        case .toggle: return "Heart or un-heart this photo"
        case .back: return "The photo before"
        case .next: return "Next photo"
        }
    }
}
