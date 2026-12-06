import SwiftUI

/// Big visible targets on both edges, the photo in the middle. The default on an iPad in
/// landscape, where thumbs sit on the bezels and a tap zone you cannot see is a worse deal than a
/// button you can.
///
/// The dominant side carries Keep and the heart toggle; the other side carries Next and Back, the
/// same four things the zones do. "Mirror zones" swaps the sides for a left-handed grip.
struct RailsOverlay: View {
    let session: CullSession
    let size: CGSize
    let zoomed: Bool

    @Environment(\.horizontalSizeClass) private var sizeClass

    private var railWidth: CGFloat {
        sizeClass == .regular ? 104 : 68
    }

    private var mirrored: Bool { session.context.mirrored }

    /// Key hints only where a keyboard is likely: a regular width means an iPad.
    private var showsKeys: Bool { sizeClass == .regular }

    var body: some View {
        HStack(spacing: 0) {
            rail(mirrored ? .dominant : .secondary)
            Spacer(minLength: 0)
                .contentShape(Rectangle())
                .gesture(
                    // The point is not needed to decide anything here; the heart blooms where
                    // the photo was tapped. Offset by the rail so it lands under the finger.
                    SpatialTapGesture()
                        .onEnded { value in
                            let point = CGPoint(x: value.location.x + railWidth, y: value.location.y)
                            session.handle(.tap(point: point, size: size))
                        }
                )
            rail(mirrored ? .secondary : .dominant)
        }
        .allowsHitTesting(!zoomed)
        // Without `.contain` the container's identifier is stamped onto every button inside it.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cull.rails")
    }

    private enum Side {
        /// Keep, and the heart toggle.
        case dominant
        /// Next, and back.
        case secondary
    }

    @ViewBuilder
    private func rail(_ side: Side) -> some View {
        VStack(spacing: 10) {
            switch side {
            case .dominant:
                railButton("Keep", "heart.fill", .favouriteAndNext, key: "F", prominent: true, accent: .heart)
                railButton("Heart on/off", "heart", .toggleFavourite, key: "H")
                if session.allowsDeletion {
                    railButton("Delete", "trash", .flagForDeletion, key: "D", accent: .delete)
                }
            case .secondary:
                railButton("Next", "chevron.right", .next, key: "space", prominent: true)
                railButton("Back", "chevron.left", .back, key: "←")
            }
        }
        .padding(.horizontal, 8)
        .frame(width: railWidth)
        .frame(maxHeight: .infinity)
        .background(.black.opacity(0.35))
    }

    private enum Accent { case none, heart, delete }

    /// `key` names the keyboard shortcut CullView registers for the same action; it is shown
    /// only on a regular-width rail, where a Magic Keyboard is likely and the rail has room.
    private func railButton(
        _ title: String,
        _ symbol: String,
        _ button: RailButton,
        key: String,
        prominent: Bool = false,
        accent: Accent = .none
    ) -> some View {
        Button {
            session.handle(.rail(button))
        } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: prominent ? .semibold : .regular))
                Text(title)
                    .font(.system(size: 10))
                if showsKeys {
                    KeyHint(key)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: prominent ? 92 : 64)
            .background(fill(prominent: prominent, accent: accent), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .accessibilityIdentifier("cull.rail.\(identifier(button))")
    }

    /// Keep is the one violet button on the rail, the way its zone is the one violet box on the
    /// guide; Delete is tinted red in Local mode.
    private func fill(prominent: Bool, accent: Accent) -> Color {
        switch accent {
        case .heart: return Theme.violet.opacity(0.35)
        case .delete: return Theme.conflict.opacity(0.35)
        case .none: return .white.opacity(prominent ? 0.16 : 0.09)
        }
    }

    private func identifier(_ button: RailButton) -> String {
        switch button {
        case .favouriteAndNext: return "favourite"
        case .toggleFavourite: return "toggle"
        case .next: return "next"
        case .back: return "back"
        case .flagForDeletion: return "delete"
        }
    }
}

/// A key name in a small bordered box, under a rail label.
private struct KeyHint: View {
    let key: String

    init(_ key: String) {
        self.key = key
    }

    var body: some View {
        Text(key)
            .font(.system(size: 9))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .overlay {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(.white.opacity(0.4), lineWidth: 1)
            }
            .padding(.top, 2)
            .accessibilityHidden(true)
    }
}
