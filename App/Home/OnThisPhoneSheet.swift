import SwiftUI

/// Behind the connection chip: what this phone holds and what waits, so the reassurance and the
/// advice live one tap away instead of pushing the ribbon down the screen. Ready to cull, the
/// changes that wait, the downloads, when Immich last heard from us, and "Try again" while the
/// server is away.
struct OnThisPhoneSheet: View {
    let model: HomeViewModel
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.navigate) private var navigate
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let connection = model.connection
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(connection.heading)
                    .scaledFont(30, design: .serif)
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("onThisPhone.heading")
                Text(connection.lead(host: model.serverHost, usesVPN: environment.network.status.usesVPN))
                    .scaledFont(14)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)

                VStack(spacing: 0) {
                    row("iphone", "Ready to cull without a network", ready)
                    Divider().padding(.leading, 46)
                    row("arrow.up.circle", changesTitle, changesDetail)
                    Divider().padding(.leading, 46)
                    row("arrow.down.circle", "Downloads", downloads)
                    Divider().padding(.leading, 46)
                    lastRow
                }
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 16))
                .padding(.top, 16)

                if connection == .serverAway {
                    TryAgainButton(filled: true)
                        .padding(.top, 16)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .padding(.bottom, 24)
        }
        .background(Theme.strip.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("onThisPhone")
    }

    private func row(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .scaledFont(18, weight: .medium)
                .foregroundStyle(Theme.violetInk)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .scaledFont(15)
                    .foregroundStyle(Theme.ink)
                Text(detail)
                    .scaledFont(13)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }

    /// "Last on Immich", with the way into the log where the details are.
    private var lastRow: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "clock")
                .scaledFont(18, weight: .medium)
                .foregroundStyle(Theme.violetInk)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Last on Immich")
                    .scaledFont(15)
                    .foregroundStyle(Theme.ink)
                HStack(spacing: 4) {
                    Text(lastOnImmich)
                        .foregroundStyle(Theme.muted)
                    Text("·").foregroundStyle(Theme.muted).accessibilityHidden(true)
                    Button("Open the log") {
                        dismiss()
                        navigate(.log)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.violetInk)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("onThisPhone.log")
                }
                .scaledFont(13)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Words

    /// "4 months · 1,160 previews · 412 MB", or that nothing is here yet.
    private var ready: String {
        let held = model.onPhone
        guard held.previews > 0 else { return "Nothing yet. Pick a month and it comes down." }
        let months = held.months == 1 ? "1 month" : "\(held.months) months"
        return "\(months) · \(Plural.previews(held.previews)) · \(ByteText.short(held.bytes))"
    }

    private var changesTitle: String {
        let pending = model.totals.pendingPush
        return pending > 0 ? "\(Plural.changes(pending)) wait to go to Immich" : "No changes waiting"
    }

    private var changesDetail: String {
        guard model.totals.pendingPush > 0 else { return "Every heart is on Immich." }
        return model.connection.holdsChanges
            ? "They go on their own. Hearts are saved the moment you tap."
            : "Going out now."
    }

    /// "July: 88 of 288 here. The rest resumes on its own." for each month on its way.
    private var downloads: String {
        let arriving = model.arriving
        guard !arriving.isEmpty else { return "Nothing on its way." }
        return arriving.map { month, state in
            let name = MonthText.name(month)
            switch state {
            case .downloading(let local, let total, _, _):
                return "\(name): \(local) of \(total) here. The rest continues in the background."
            case .waiting(let local, let total, _, let reason):
                return "\(name): \(local) of \(total) here. The rest \(reason.resumes.lowercasedFirst)"
            case .paused(let local, let total, let cause):
                switch cause {
                case .storage:
                    return "\(name): \(local) of \(total) here, paused for storage."
                case .failed(let count):
                    return "\(name): \(local) of \(total) here, \(Plural.previews(count)) failed."
                case .incomplete:
                    return "\(name): \(local) of \(total) here, paused."
                }
            default:
                return "\(name) is queued."
            }
        }.joined(separator: "\n")
    }

    private var lastOnImmich: String {
        guard let at = environment.pushCoordinator.lastPushedAt else { return "Nothing pushed yet" }
        let when = ClockText.when(at, now: environment.dateSource.now())
        return when.prefix(1).uppercased() + when.dropFirst()
    }
}
