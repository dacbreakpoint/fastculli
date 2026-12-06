import SwiftUI

/// First screen on a fresh install: explains what FastCulli does in three calm points and lets
/// the user choose either pure on-device Apple Photos culling (no server required) or connecting
/// an Immich server.
struct WelcomeStep: View {
    var onUseLocal: () -> Void
    var onUseImmich: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                badge
                    .padding(.top, 12)

                Text("Fast, calm photo culling.")
                    .scaledFont(32, design: .serif)
                    .foregroundStyle(Theme.ink)
                    .padding(.top, 18)
                    .accessibilityIdentifier("welcome.title")

                Text("Work through your library one month at a time — right on this \(DeviceWord.current) with Apple Photos, or connected to your Immich server.")
                    .scaledFont(14.5)
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(3)
                    .padding(.top, 8)

                VStack(alignment: .leading, spacing: 16) {
                    featureRow(
                        symbol: "calendar",
                        title: "Month by month",
                        detail: "Your whole library as a timeline. Pick up right where you stopped."
                    )
                    featureRow(
                        symbol: "hand.tap",
                        title: "Built for two thumbs",
                        detail: "One thumb hearts, the other moves on. Swipe down to mark unwanted shots."
                    )
                    featureRow(
                        symbol: "shield.checkered",
                        title: "Safe by design",
                        detail: "Review every photo before moving it to Recently Deleted. Nothing leaves your \(DeviceWord.current) without you."
                    )
                }
                .panel()
                .padding(.top, 22)
            }
            .frame(maxWidth: 540, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) { footer }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.welcome")
    }

    private var badge: some View {
        HStack(spacing: 12) {
            Image("AppIconArtwork")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(Theme.ink.opacity(0.08), lineWidth: 0.75)
                }
                .shadow(color: Theme.ink.opacity(0.1), radius: 6, y: 2)
            VStack(alignment: .leading, spacing: 2) {
                Text("FastCulli")
                    .scaledFont(18, weight: .semibold)
                    .foregroundStyle(Theme.ink)
                Text("Local Photos · Immich")
                    .scaledFont(12.5)
                    .foregroundStyle(Theme.muted)
            }
        }
        .accessibilityHidden(true)
    }

    private func featureRow(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.violetInk)
                .frame(width: 34, height: 34)
                .background(Theme.violet.opacity(0.12), in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .scaledFont(14.5, weight: .semibold)
                    .foregroundStyle(Theme.ink)
                Text(detail)
                    .scaledFont(13)
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("Use photos on this \(DeviceWord.current)", action: onUseLocal)
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("welcome.useLocal")

            Button("Connect an Immich server", action: onUseImmich)
                .buttonStyle(SecondaryButtonStyle(fills: true))
                .accessibilityIdentifier("welcome.useImmich")

            Text("No Immich server required. You can connect one any time in Settings.")
                .scaledFont(12)
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .center)
                .multilineTextAlignment(.center)
                .padding(.top, 2)
        }
        .frame(maxWidth: 540)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .background(Theme.paper)
    }
}
