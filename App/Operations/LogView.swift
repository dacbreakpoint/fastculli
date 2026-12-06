import SwiftUI

/// Sync run summaries, failures, conflicts, push results and discards, newest first. One coloured
/// dot per level is the whole vocabulary: green went well, orange needs a look, red went wrong.
struct LogView: View {
    let model: HomeViewModel

    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                OpsTitle("Log", sentence: sentence)

                if !model.logLoaded {
                    SkeletonRows(count: 7)
                } else if model.log.isEmpty {
                    OpsEmptyState(
                        title: "Nothing logged yet",
                        symbol: "list.bullet.rectangle",
                        sentence: "Sync runs, pushes and removed previews write a line here."
                    )
                    .padding(.top, 40)
                } else {
                    SettingsCard {
                        ForEach(Array(model.log.enumerated()), id: \.offset) { index, entry in
                            if index > 0 { SettingsSeparator() }
                            row(entry)
                        }
                    }
                    SettingsNote("Keeps the last 500 entries or 30 days.")
                        .padding(.top, 8)
                }
            }
            .padding(.bottom, 28)
        }
        .opsScreen()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: model.logText(), preview: SharePreview("FastCulli log")) {
                    Image(systemName: "square.and.arrow.up")
                        .foregroundStyle(Theme.violet)
                }
                .accessibilityLabel("Share the log")
                .accessibilityIdentifier("log.share")
            }
        }
        // Read on arrival, and again whenever a run ends, so the summary line it wrote is here.
        .task(id: model.sync.state.busy) { await model.loadLog() }
    }

    private var sentence: String {
        let count = model.log.count
        return "\(count) entr\(count == 1 ? "y" : "ies") · newest first"
    }

    private func row(_ entry: LogEntry) -> some View {
        SettingsRow(alignment: .top) {
            Circle()
                .fill(colour(entry.level))
                .frame(width: 8, height: 8)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.message)
                    .scaledFont(12, weight: entry.summary ? .medium : .regular)
                    .foregroundStyle(Theme.ink)
                    .lineSpacing(1)
                    .multilineTextAlignment(.leading)
                if let assetId = entry.assetId {
                    Text(assetId)
                        .font(.system(size: 10).monospaced())
                        .foregroundStyle(Theme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(RelativeText.ago(entry.at, now: environment.dateSource.now()))
                .scaledFont(11)
                .foregroundStyle(Theme.muted)
                .fixedSize()
                .padding(.top, 1)
        }
        .contentShape(Rectangle())
        // Hold a line to copy it: the push lines carry photo ids worth pasting into Immich.
        .contextMenu {
            Button("Copy line", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = entry.message + (entry.assetId.map { " [\($0)]" } ?? "")
            }
        }
    }

    private func colour(_ level: LogLevel) -> Color {
        switch level {
        case .info: return Theme.muted
        case .ok: return Theme.ok
        case .warn: return Theme.removed
        case .bad: return Theme.conflict
        }
    }
}
