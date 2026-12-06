import SwiftUI

/// The zone guide: dashed violet outlines over the three tap zones with a word each, drawn over
/// the first photo of a Session.
///
/// It takes the first tap itself and only puts itself away. Deciding about a photo you have not
/// properly seen yet would be worse than one extra tap. The photo is dimmed enough that the
/// outlines and words read on any photo, bright or busy, while it still shows through.
struct CullCoach: View {
    let session: CullSession
    let size: CGSize

    private var mirrored: Bool { session.context.mirrored }

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()

            switch session.methodKind {
            case .zones:
                zones
            case .rails:
                railsCaption
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { session.dismissCoach() }
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cull.coach")
        .accessibilityAction { session.dismissCoach() }
    }

    // MARK: - Zones

    private var zones: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(CullZone.allCases.enumerated()), id: \.offset) { _, zone in
                let rect = ZoneGeometry.rect(for: zone, in: size, mirrored: mirrored)
                ZoneCard(zone: zone)
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }

            VStack(spacing: 8) {
                Spacer()
                if session.allowsDeletion {
                    caption("Swipe down or tap trash to mark for deletion")
                }
                caption("Tap anywhere to begin")
                    .padding(.bottom, 36)
            }
            .frame(width: size.width, height: size.height)
        }
    }

    /// One dashed box per zone. The frame comes from the same geometry the taps use, so the
    /// picture and the hit areas cannot drift apart.
    private struct ZoneCard: View {
        let zone: CullZone

        var body: some View {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(
                    Theme.violet,
                    style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [10, 7])
                )
                // A dark edge under the dashes, so they hold on a violet or a dark photo too.
                .shadow(color: .black.opacity(0.6), radius: 2)
                .padding(8)
                .overlay {
                    VStack(spacing: 5) {
                        icon
                            .frame(width: 30, height: 30)
                        Text(title)
                            .font(.system(size: 20, weight: .bold))
                        Text(detail)
                            .font(.system(size: 14, weight: .medium))
                            .multilineTextAlignment(.center)
                            .opacity(0.9)
                            .padding(.horizontal, 12)
                    }
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.7), radius: 4, y: 1)
                }
        }

        @ViewBuilder
        private var icon: some View {
            switch zone {
            case .toggle:
                // The one filled violet heart on the guide: this is the zone that decides.
                Image(systemName: "heart.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Theme.violet)
            case .back:
                Image(systemName: "chevron.left")
                    .font(.system(size: 24, weight: .bold))
            case .next:
                Image(systemName: "chevron.right")
                    .font(.system(size: 24, weight: .bold))
            }
        }

        private var title: String {
            switch zone {
            case .toggle: return "Heart"
            case .back: return "Back"
            case .next: return "Next"
            }
        }

        private var detail: String {
            switch zone {
            case .toggle: return "on or off, stay here"
            case .back: return "the photo before"
            case .next: return "move on, decide nothing"
            }
        }
    }

    // MARK: - Rails

    private var railsCaption: some View {
        VStack(spacing: 10) {
            Image(systemName: "hand.tap")
                .font(.largeTitle)
            Text("The buttons on both edges cull.")
                .font(.headline)
            caption("Tap anywhere to begin")
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.7), radius: 6)
        .padding(28)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.black.opacity(0.78), in: Capsule())
            .padding(.horizontal, 20)
    }
}
