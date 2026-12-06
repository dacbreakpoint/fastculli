import SwiftUI

/// Loading states, the house rules. A screen that is reading its data draws the *shape* of what
/// is coming, greyed out and gently shimmering, never a blank page, a spinner in the middle, or
/// worse, its empty state ("Nothing logged yet") for the half second before the rows arrive.
///
/// 1. First load: a skeleton in the shape of the content (`skeleton(_:)` over placeholder
///    content, or `SkeletonRows` / `SkeletonGrid`).
/// 2. Refresh: keep what is on screen and swap it when the new data lands. Nothing flashes.
/// 3. Empty: only once the read has finished and found nothing (`loaded && isEmpty`).
/// 4. Long work (downloads, pushes): inline progress with words, next to the thing that is busy.
/// 5. Reads run off the main thread and never block a tap; a screen is interactive while it loads
///    except for the skeleton itself.
extension View {
    /// Greys the view out as a placeholder and shimmers it while `loading` is true. The view
    /// keeps its layout, so nothing jumps when the real content arrives.
    func skeleton(_ loading: Bool) -> some View {
        modifier(SkeletonModifier(loading: loading))
    }
}

private struct SkeletonModifier: ViewModifier {
    let loading: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .redacted(reason: loading ? .placeholder : [])
            .overlay {
                if loading {
                    Shimmer(animated: !reduceMotion)
                        .allowsHitTesting(false)
                }
            }
            .allowsHitTesting(!loading)
            .accessibilityHidden(loading)
            .accessibilityLabel(loading ? "Loading" : "")
            .animation(.easeOut(duration: 0.2), value: loading)
    }
}

/// A soft band of light moving across the placeholder, so it reads as "coming" rather than
/// "broken". Still when the person prefers reduced motion.
private struct Shimmer: View {
    let animated: Bool
    @State private var phase: CGFloat = -1

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            LinearGradient(
                colors: [.clear, Theme.paper.opacity(0.55), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: width * 0.6)
            .offset(x: animated ? phase * width : width * 0.2)
            .onAppear {
                guard animated else { return }
                withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) {
                    phase = 1.4
                }
            }
        }
        .clipped()
    }
}

/// A card of grey rows the height of the real ones, for the log, the conflicts and the storage
/// screens while they read.
struct SkeletonRows: View {
    var count = 6

    var body: some View {
        SettingsCard {
            ForEach(0..<count, id: \.self) { index in
                if index > 0 { SettingsSeparator() }
                SettingsRow(alignment: .top) {
                    Circle()
                        .fill(Theme.greyBar)
                        .frame(width: 8, height: 8)
                        .padding(.top, 4)
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule()
                            .fill(Theme.greyBar)
                            .frame(width: index.isMultiple(of: 2) ? 210 : 150, height: 10)
                        Capsule()
                            .fill(Theme.greyBar.opacity(0.6))
                            .frame(width: 90, height: 8)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .skeleton(true)
        .accessibilityIdentifier("skeleton.rows")
    }
}

/// Grey squares where the thumbnails will be, in the Grid's own column count.
struct SkeletonGrid: View {
    var columns: Int
    var rows = 6
    var spacing: CGFloat = 5

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: columns),
            spacing: spacing
        ) {
            ForEach(0..<(columns * rows), id: \.self) { _ in
                RoundedRectangle(cornerRadius: 4)
                    .fill(Theme.greyBar.opacity(0.7))
                    .aspectRatio(1, contentMode: .fit)
            }
        }
        .padding(.horizontal, 16)
        .skeleton(true)
        .accessibilityIdentifier("skeleton.grid")
    }
}

extension MonthCount {
    /// Twelve months of made-up sizes for the ribbon's skeleton, so the bars have the shape of a
    /// year before the database has answered. Deterministic, so nothing jitters between launches.
    static func placeholders(today: MonthKey) -> [MonthCount] {
        let sizes = [180, 320, 240, 410, 150, 290, 360, 220, 480, 260, 330, 200]
        return sizes.enumerated().map { offset, size in
            MonthCount(month: today.advanced(byMonths: offset - 11), serverCount: size, countedAt: .distantPast)
        }
    }
}
