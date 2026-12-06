import SwiftUI

/// Guided setup for users who choose Local Apple Photos culling: shows the thumb zones on a small
/// phone with a legend, including swipe-down deletion, explains iOS's batch confirmation safety net,
/// and requests Photos permission before opening Local Home.
struct LocalSetupStep: View {
    var onFinish: () -> Void

    @Environment(AppEnvironment.self) private var environment
    @State private var authorization: LocalAuthorizationStatus = .notDetermined
    @State private var requesting = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Cull right from Apple Photos.")
                    .scaledFont(28, design: .serif)
                    .foregroundStyle(Theme.ink)
                    .padding(.top, 6)

                Text("No account, no server, and no extra copies taking up storage. FastCulli reads your library directly on this \(DeviceWord.current).")
                    .scaledFont(14)
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(2)
                    .padding(.top, 8)

                gestureGuideCard
                    .padding(.top, 18)

                Text("Photos you mark for deletion stay safe until you review the preview grid and confirm — then iOS moves them to Recently Deleted for 30 days.")
                    .scaledFont(12.5)
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(2)
                    .padding(.top, 14)
            }
            .frame(maxWidth: 540, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) { footer }
        .onAppear {
            authorization = environment.localLibrary.authorizationStatus()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.localSetup")
    }

    /// The thumb zones on a small phone, drawn from the same geometry the viewer taps with, next
    /// to a legend. It looks like the guide over the first photo, so that screen is familiar.
    private var gestureGuideCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("How culling works")
                    .scaledFont(15, weight: .semibold)
                    .foregroundStyle(Theme.ink)
                Text("Hold your \(DeviceWord.current) with both hands: one thumb hearts, the other moves on.")
                    .scaledFont(12.5)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .center, spacing: 18) {
                MiniPhone()
                    .frame(width: 112, height: 232)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 14) {
                    legendRow(symbol: "heart.fill", tint: Theme.violet, title: "Heart", detail: "Tap the top-left")
                    legendRow(symbol: "chevron.right", tint: Theme.ink, title: "Next", detail: "Tap the right half")
                    legendRow(symbol: "chevron.left", tint: Theme.ink, title: "Back", detail: "Tap the bottom-left")
                    legendRow(symbol: "arrow.down", tint: Theme.conflict, title: "Delete", detail: "Swipe down, or tap the trash")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .panel()
    }

    private func legendRow(symbol: String, tint: Color, title: String, detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(tint.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .scaledFont(14, weight: .semibold)
                    .foregroundStyle(Theme.ink)
                Text(detail)
                    .scaledFont(12.5)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// A phone with a stand-in photo and the three zones outlined on it.
    private struct MiniPhone: View {
        var body: some View {
            GeometryReader { proxy in
                let inset: CGFloat = 5
                let screen = CGSize(width: proxy.size.width - inset * 2, height: proxy.size.height - inset * 2)
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 22)
                        .fill(Theme.ink)
                    ZStack(alignment: .topLeading) {
                        LinearGradient(
                            colors: [
                                Color(red: 0.55, green: 0.72, blue: 0.84),
                                Color(red: 0.36, green: 0.53, blue: 0.58),
                                Color(red: 0.27, green: 0.45, blue: 0.36),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        Color.black.opacity(0.3)
                        ForEach(Array(CullZone.allCases.enumerated()), id: \.offset) { _, zone in
                            let rect = ZoneGeometry.rect(for: zone, in: screen, mirrored: false)
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(Theme.violet, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 4]))
                                .padding(3)
                                .overlay {
                                    Image(systemName: Self.symbol(for: zone))
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundStyle(zone == .toggle ? Theme.violet : .white)
                                        .shadow(color: .black.opacity(0.5), radius: 2)
                                }
                                .frame(width: rect.width, height: rect.height)
                                .offset(x: rect.minX, y: rect.minY)
                        }
                    }
                    .frame(width: screen.width, height: screen.height)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .offset(x: inset, y: inset)
                }
            }
        }

        private static func symbol(for zone: CullZone) -> String {
            switch zone {
            case .toggle: return "heart.fill"
            case .back: return "chevron.left"
            case .next: return "chevron.right"
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if authorization == .notDetermined {
                Button(requesting ? "Requesting access…" : "Allow Photos access & start") {
                    Task {
                        requesting = true
                        authorization = await environment.localLibrary.requestAuthorization()
                        requesting = false
                        onFinish()
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(requesting)
                .accessibilityIdentifier("onboarding.localAllow")

                Button("Not now, explore first", action: onFinish)
                    .buttonStyle(.plain)
                    .scaledFont(13)
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("onboarding.localLater")
            } else {
                Button("Start culling", action: onFinish)
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("onboarding.localStart")
            }
        }
        .frame(maxWidth: 540)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background(Theme.paper)
    }
}
