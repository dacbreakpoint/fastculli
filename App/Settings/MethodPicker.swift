import SwiftUI

/// How the viewer reads your taps: follow the device, or pin it to Zones or Rails. Pushed from
/// the Method row in Settings.
struct MethodPicker: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                OpsTitle("Method", sentence: "How you tell FastCulli what you decided.")

                SettingsCard {
                    row(
                        nil,
                        title: "Follow this device",
                        note: "Zones on iPhone, Rails on an iPad in landscape",
                        identifier: "settings.method.auto"
                    )
                    SettingsSeparator()
                    row(
                        .zones,
                        title: CullingMethodKind.zones.title,
                        note: CullingMethodKind.zones.blurb,
                        identifier: "settings.method.zones"
                    )
                    SettingsSeparator()
                    row(
                        .rails,
                        title: CullingMethodKind.rails.title,
                        note: CullingMethodKind.rails.blurb,
                        identifier: "settings.method.rails"
                    )
                }

                zoneIllustration
                    .frame(maxWidth: .infinity)
                    .padding(.top, 18)

                Text(illustrationNote)
                    .scaledFont(11)
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.top, 10)
            }
            .padding(.bottom, 28)
        }
        .opsScreen()
    }

    private func row(
        _ kind: CullingMethodKind?,
        title: String,
        note: String,
        identifier: String
    ) -> some View {
        Button {
            environment.settings.cullingMethodOverride = kind
        } label: {
            SettingsRow(alignment: .top) {
                SettingsLabel(title, note: note)
                Image(systemName: "checkmark")
                    .scaledFont(13, weight: .bold)
                    .foregroundStyle(Theme.violet)
                    .opacity(environment.settings.cullingMethodOverride == kind ? 1 : 0)
                    .padding(.top, 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(environment.settings.cullingMethodOverride == kind ? [.isSelected] : [])
    }

    // MARK: - The three zones, drawn

    private var illustrationNote: String {
        environment.settings.mirrorZones
            ? "The three zones, mirrored for the left hand."
            : "The three zones. Mirror them for the left hand in Culling."
    }

    private struct Zone {
        var title: String
        var fill: Double
        var accent: Bool
    }

    private let heart = Zone(title: "Heart", fill: 0.12, accent: true)
    private let back = Zone(title: "Back", fill: 0, accent: false)
    private let next = Zone(title: "Next", fill: 0.04, accent: false)

    private var mirrored: Bool { environment.settings.mirrorZones }

    /// The split half (heart above back) on the left, the tall Next on the right. Mirroring swaps
    /// the halves, which is exactly what "mirror zones" does to the real screen.
    private var zoneIllustration: some View {
        HStack(spacing: 0) {
            if mirrored { cell(next) }
            VStack(spacing: 0) {
                cell(heart)
                cell(back)
            }
            if !mirrored { cell(next) }
        }
        .frame(width: 120, height: 200)
        .overlay { creases }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Theme.violet, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            mirrored
                ? "Top right Heart, bottom right Back, the whole left half Next"
                : "Top left Heart, bottom left Back, the whole right half Next"
        )
    }

    private func cell(_ zone: Zone) -> some View {
        Text(zone.title)
            .scaledFont(11, weight: .semibold)
            .foregroundStyle(zone.accent ? Theme.violet : Theme.muted)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.violet.opacity(zone.fill))
    }

    private var creases: some View {
        GeometryReader { proxy in
            Path { path in
                path.move(to: CGPoint(x: proxy.size.width / 2, y: 0))
                path.addLine(to: CGPoint(x: proxy.size.width / 2, y: proxy.size.height))
                let splitStart: CGFloat = environment.settings.mirrorZones ? proxy.size.width / 2 : 0
                path.move(to: CGPoint(x: splitStart, y: proxy.size.height / 2))
                path.addLine(to: CGPoint(x: splitStart + proxy.size.width / 2, y: proxy.size.height / 2))
            }
            .stroke(Theme.violet.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
    }
}
