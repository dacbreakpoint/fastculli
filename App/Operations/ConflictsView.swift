import SwiftUI

/// What was overridden: the server had changed since the download and disagreed with the Verdict,
/// so the local decision won and was logged. This is the place to eyeball it.
struct ConflictsView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var conflicts: [PhotoRow] = []
    @State private var loaded = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                OpsTitle("Conflicts", sentence: sentence)

                if !loaded {
                    SkeletonRows(count: 4)
                } else if conflicts.isEmpty {
                    OpsEmptyState(
                        title: "No conflicts",
                        symbol: "checkmark.circle",
                        sentence: "Nothing you decided has been overridden by a change on the server."
                    )
                    .padding(.top, 40)
                } else {
                    SettingsCard {
                        ForEach(Array(conflicts.enumerated()), id: \.element.id) { index, photo in
                            if index > 0 { SettingsSeparator() }
                            row(photo)
                        }
                    }
                    SettingsNote("Local wins, and it is written here so you can look.")
                        .padding(.top, 8)
                }
            }
            .padding(.bottom, 28)
        }
        .opsScreen()
        .task {
            conflicts = (try? await environment.repository.conflicts()) ?? []
            loaded = true
        }
    }

    private var sentence: String {
        let count = conflicts.count
        guard count > 0 else { return "Where Immich changed its mind after you downloaded." }
        return "\(count) photo\(count == 1 ? "" : "s") where Immich changed its mind after you downloaded."
    }

    private func row(_ photo: PhotoRow) -> some View {
        SettingsRow(alignment: .top) {
            ThumbnailView(assetId: photo.id, month: photo.month, size: .thumbnail, maxPixel: 120)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottomTrailing) {
                    badge(photo).offset(x: 4, y: 4)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(when(photo))
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(Theme.ink)
                Text(explanation(photo))
                    .scaledFont(11)
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(1)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conflict.\(photo.id)")
    }

    @ViewBuilder
    private func badge(_ photo: PhotoRow) -> some View {
        if let look = FavouriteLook(photo: photo) {
            Image(systemName: look.symbol)
                .scaledFont(9, weight: .bold)
                .foregroundStyle(look.colour)
                .frame(width: 16, height: 16)
                .background(Theme.panel, in: Circle())
                .shadow(color: Theme.ink.opacity(0.25), radius: 2, y: 1)
                .accessibilityLabel(look.title)
                .accessibilityIdentifier("badge.\(look.state).\(photo.id)")
        }
    }

    /// "Tue 15 Sep · 18:40"
    private func when(_ photo: PhotoRow) -> String {
        let day = photo.localDateTime.formatted(
            .dateTime.weekday(.abbreviated).day().month(.abbreviated)
        )
        let time = photo.localDateTime.formatted(.dateTime.hour().minute())
        return "\(day) · \(time)"
    }

    private func explanation(_ photo: PhotoRow) -> String {
        photo.verdictValue == .notFavourite
            ? "You removed the heart. Immich had hearted it since the download. Yours won and was pushed."
            : "You hearted it. Immich had un-hearted it since the download. Yours won and was pushed."
    }
}
