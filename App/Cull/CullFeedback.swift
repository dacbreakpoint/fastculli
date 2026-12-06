import SwiftUI

/// A heart that blooms where the thumb tapped and rises towards the tally, so a decision is seen
/// at the place it was made and the eye never has to leave the photo to check. Violet for a new
/// heart, gold for one Immich already had, white for a heart taken away or put back: the same
/// table the badges and the trail use.
struct HeartBloom: View {
    let confirmed: CullSession.Confirmed
    /// Where a bloom without a tap point starts: the heart button.
    let fallback: CGPoint

    private struct Frame {
        var scale = 0.3
        var opacity = 0.0
        var rise = 0.0
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 76, weight: .semibold))
            .foregroundStyle(colour)
            .shadow(color: glow, radius: 18)
            .keyframeAnimator(initialValue: Frame(), repeating: false) { content, frame in
                content
                    .scaleEffect(frame.scale)
                    .opacity(frame.opacity)
                    .offset(y: frame.rise)
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    SpringKeyframe(1.05, duration: 0.2, spring: .snappy)
                    CubicKeyframe(0.9, duration: 0.35)
                }
                KeyframeTrack(\.opacity) {
                    LinearKeyframe(1, duration: 0.15)
                    LinearKeyframe(1, duration: 0.12)
                    LinearKeyframe(0, duration: 0.28)
                }
                KeyframeTrack(\.rise) {
                    LinearKeyframe(0, duration: 0.2)
                    CubicKeyframe(-40, duration: 0.35)
                }
            }
            .position(confirmed.point ?? fallback)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityIdentifier("cull.confirmation.\(identifier)")
    }

    private var symbol: String {
        switch confirmed.kind {
        case .favourited, .alreadyFavourite: return "heart.fill"
        case .unfavourited: return "heart.slash"
        case .restored: return "heart"
        case .flaggedForDeletion: return "trash.fill"
        case .unflaggedForDeletion: return "arrow.uturn.backward.circle.fill"
        }
    }

    private var colour: Color {
        switch confirmed.kind {
        case .favourited: return Theme.viewerViolet
        case .alreadyFavourite: return Theme.gold
        case .unfavourited, .restored, .unflaggedForDeletion: return .white.opacity(0.9)
        case .flaggedForDeletion: return Theme.conflict
        }
    }

    private var glow: Color {
        switch confirmed.kind {
        case .favourited: return Theme.violet.opacity(0.9)
        case .alreadyFavourite: return Theme.gold.opacity(0.7)
        case .flaggedForDeletion: return Theme.conflict.opacity(0.85)
        case .unfavourited, .restored, .unflaggedForDeletion: return .clear
        }
    }

    private var title: String {
        switch confirmed.kind {
        case .favourited: return "Hearted"
        case .alreadyFavourite: return "Already a favourite"
        case .unfavourited: return "Heart removed"
        case .restored: return "Heart put back"
        case .flaggedForDeletion: return "Marked for deletion"
        case .unflaggedForDeletion: return "Removed from deletion"
        }
    }

    private var identifier: String {
        switch confirmed.kind {
        case .favourited: return "favourited"
        case .alreadyFavourite: return "already"
        case .unfavourited: return "unfavourited"
        case .restored: return "restored"
        case .flaggedForDeletion: return "flaggedForDeletion"
        case .unflaggedForDeletion: return "unflaggedForDeletion"
        }
    }
}

/// Calm transient `+1` / `−1` badge that floats up briefly when a heart is added or removed,
/// without keeping a distracting persistent counter capsule over the photo.
/// Retains an invisible accessibility element (`cull.tally`) so VoiceOver & UI tests can still
/// read the running month heart count cleanly.
struct HeartTally: View {
    let count: Int

    @State private var change: Change?

    private struct Change: Identifiable, Equatable {
        let id = UUID()
        var delta: Int
    }

    private struct Lift {
        var rise = 6.0
        var opacity = 1.0
    }

    var body: some View {
        ZStack {
            // Invisible 1×1 anchor so VoiceOver and tests keep reading the running total.
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(count == 1 ? "1 heart in this month" : "\(count) hearts in this month")
                .accessibilityIdentifier("cull.tally")

            if let change {
                HStack(spacing: 3) {
                    Image(systemName: change.delta > 0 ? "heart.fill" : "heart.slash")
                        .font(.system(size: 11, weight: .semibold))
                    Text(change.delta > 0 ? "+\(change.delta)" : "\u{2212}\(-change.delta)")
                        .font(.system(size: 14, weight: .bold).monospacedDigit())
                }
                .foregroundStyle(change.delta > 0 ? Theme.viewerViolet : .white.opacity(0.88))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.black.opacity(0.5), in: Capsule())
                .id(change.id)
                .keyframeAnimator(initialValue: Lift(), repeating: false) { content, value in
                    content.offset(y: value.rise).opacity(value.opacity)
                } keyframes: { _ in
                    KeyframeTrack(\.rise) { CubicKeyframe(-14, duration: 0.7) }
                    KeyframeTrack(\.opacity) { LinearKeyframe(0, duration: 0.7) }
                }
                .accessibilityHidden(true)
            }
        }
        .frame(height: 24)
        .onChange(of: count) { old, new in
            guard new != old else { return }
            change = Change(delta: new - old)
        }
        .task(id: change?.id) {
            guard change != nil else { return }
            try? await Task.sleep(for: .milliseconds(750))
            if !Task.isCancelled { change = nil }
        }
        .allowsHitTesting(false)
    }
}

/// Where the cursor is in the Session, as a 2 pt violet line along the top edge: position at a
/// glance, without reading the counter.
struct SessionProgressLine: View {
    let progress: Double

    var body: some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(Theme.violet)
                .frame(width: geometry.size.width * min(max(progress, 0), 1), height: 2)
                .animation(.easeOut(duration: 0.25), value: progress)
        }
        .frame(height: 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
