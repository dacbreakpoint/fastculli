import SwiftUI

// The pieces of Home that the phone and the iPad sidebar draw alike. HomeView and HomeSidebar
// lay them out; what each one says is decided here once.

/// The top bar: "82,918 photos · 4,231 hearts", the connection chip and the gear. The network is
/// said here, once, in the chip.
struct HomeTopBar: View {
    let model: HomeViewModel
    var openSettings: () -> Void
    @Environment(AppEnvironment.self) private var environment
    @State private var showsSheet = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // At these sizes the three do not fit one line: the chip and the gear keep the
                // top, the totals go under them.
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        chip
                        Spacer(minLength: 4)
                        settings
                    }
                    eyebrow
                }
            } else {
                HStack(spacing: 8) {
                    eyebrow
                    Spacer(minLength: 4)
                    chip
                    settings
                }
            }
        }
        .frame(minHeight: 36)
        .sheet(isPresented: $showsSheet) {
            OnThisPhoneSheet(model: model)
                .preferredColorScheme(environment.settings.appearance.colorScheme)
        }
    }

    private var eyebrow: some View {
        eyebrowText
            .scaledFont(13, weight: .semibold)
            .foregroundStyle(Theme.muted)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(0.8)
            .accessibilityLabel(model.eyebrow)
            .accessibilityIdentifier("home.eyebrow")
    }

    @ViewBuilder
    private var chip: some View {
        if environment.isConfigured {
            ConnectionChip(model: model) { showsSheet = true }
        }
    }

    private var settings: some View {
        Button(action: openSettings) {
            Image(systemName: "gearshape")
                .scaledFont(18, weight: .medium)
                .foregroundStyle(Theme.muted)
                .frame(minWidth: 36, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("home.settings")
    }

    /// "82,918 photos · 4,231 hearts": the hearts in violet, as the mockups draw it.
    private var eyebrowText: Text {
        let parts = model.eyebrowParts
        var text = Text(parts.lead)
        if let accent = parts.accent { text = text + Text(accent).foregroundStyle(Theme.violetInk) }
        return text
    }
}

/// One calm word for the network: "Synced 08:40", "Offline", "Patchy network", "Server away",
/// "Wi-Fi only". Ink on white, never red or orange, because a network that is away loses
/// nothing. A tap opens "On this phone".
struct ConnectionChip: View {
    let model: HomeViewModel
    var action: () -> Void
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        let connection = model.connection
        let title = connection.title(now: environment.dateSource.now())
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: connection.symbol)
                    .scaledFont(13, weight: .medium)
                Text(title)
                    .scaledFont(13, weight: .medium)
                    .lineLimit(1)
            }
            .foregroundStyle(Theme.ink)
            .padding(.leading, 9)
            .padding(.trailing, 11)
            .frame(height: 30)
            .background(Theme.panel, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.06), lineWidth: 1))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Connection: \(title)")
        .accessibilityHint("Opens On this phone")
        .accessibilityIdentifier("home.connection")
    }
}

/// Shown only while changes wait: how many, that they go on their own, and when Immich last
/// heard from us. An ink glyph on a tinted strip; nothing here is a warning.
struct QueueStrip: View {
    let model: HomeViewModel
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        if let line = QueueLine.make(
            connection: model.connection,
            pending: model.totals.pendingPush,
            lastPushedAt: environment.pushCoordinator.lastPushedAt,
            now: environment.dateSource.now(),
            host: model.serverHost,
            device: DeviceWord.current,
            usesVPN: environment.network.status.usesVPN
        ) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: line.symbol)
                    .scaledFont(15, weight: .medium)
                    .foregroundStyle(Theme.ink)
                    .frame(width: 28, height: 28)
                    .background(Theme.panel, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    (Text(line.lead).fontWeight(.semibold) + Text(line.rest.map { " " + $0 } ?? ""))
                        .scaledFont(14)
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = line.detail {
                        Text(detail)
                            .scaledFont(13)
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if line.offersTryAgain {
                        TryAgainButton()
                            .scaledFont(13, weight: .semibold)
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
            }
            .lineSpacing(1.5)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.queueStrip, in: RoundedRectangle(cornerRadius: 14))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home.queue")
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// "Try again": ask the server once more, now.
struct TryAgainButton: View {
    var filled = false
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        let health = environment.serverHealth
        let title = health.isSlowConnecting ? "Still waiting…" : (health.checking ? "Checking…" : "Try again")
        Group {
            if filled {
                Button(title) { Task { await health.check() } }
                    .buttonStyle(PrimaryButtonStyle())
            } else {
                Button(title) { Task { await health.check() } }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.violetInk)
            }
        }
        .disabled(health.checking)
        .accessibilityIdentifier("home.connection.retry")
    }
}

/// What just happened, and the states that are not the network's: the newest event (a run's
/// summary, a push's result, an error), a note from the automatic look, previews that failed.
struct HomeStatusStrip: View {
    let model: HomeViewModel
    @Environment(AppEnvironment.self) private var environment
    private var sync: SyncCoordinator { environment.syncCoordinator }

    var body: some View {
        let lines = self.lines
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(line.text)
                            .foregroundStyle(line.tone == .bad ? Theme.conflict : Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        if let action = line.action {
                            Text("·").foregroundStyle(Theme.muted).accessibilityHidden(true)
                            Button(action.0, action: action.1)
                                .buttonStyle(.plain)
                                .foregroundStyle(Theme.violetInk)
                                .fontWeight(.semibold)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .scaledFont(13)
            .lineSpacing(2)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.strip, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.ink.opacity(0.06), lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home.status")
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var lines: [StatusLine] {
        var lines: [StatusLine] = []
        // One event, the newest, whoever raised it: a run's summary, a push's result or an error.
        // The lines after it describe a state, not something that happened, so they stay.
        if let event = HomeStatus.latest(
            [model.latestEvent, sync.state.latestEvent, environment.pushCoordinator.latestEvent],
            now: environment.dateSource.now()
        ) {
            lines.append(StatusLine(text: event.text, tone: event.tone == .bad ? .bad : .plain))
        }
        // "Offline. Everything already downloaded still works." and its kin are the chip's to
        // say; the strip keeps only a note the network has nothing to do with.
        if let note = sync.state.autoSyncNote, !model.connection.speaksForTheNetwork {
            lines.append(StatusLine(text: note, tone: .plain))
        }
        if model.totals.failed > 0 {
            lines.append(StatusLine(
                text: "\(Plural.previews(model.totals.failed)) failed after 3 attempts",
                tone: .plain,
                action: ("Retry", { Task { await sync.retryFailed() } })
            ))
        }
        return lines
    }

    private struct StatusLine {
        enum Tone { case plain, bad }
        var text: String
        var tone: Tone
        var action: (String, () -> Void)?
    }
}

private extension Connection {
    /// The chip already says why something does not run.
    var speaksForTheNetwork: Bool {
        switch self {
        case .offline, .serverAway, .wifiOnly, .slowConnecting: return true
        case .synced, .syncing, .connecting, .pushing, .patchy: return false
        }
    }
}

/// A job that is not a download (looking for new photos, counting, removing previews) says what
/// it is doing here, with Stop. A download is drawn on its month's bar and in its panel instead.
struct HomeActivityLine: View {
    @Environment(AppEnvironment.self) private var environment
    private var sync: SyncCoordinator { environment.syncCoordinator }

    var body: some View {
        if sync.state.busy, sync.state.downloadingMonths.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(sync.state.activity ?? "Working…")
                    .lineLimit(1)
                Spacer()
                Button("Stop") { sync.stopActivity() }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.violetInk)
                    .fontWeight(.semibold)
                    .frame(minHeight: 32)
                    .accessibilityIdentifier("home.stop")
            }
            .scaledFont(13)
            .foregroundStyle(Theme.muted)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home.progress")
        }
    }
}

/// The selected month's panel, wired to the jobs and the routes.
struct HomeMonthPanel: View {
    let model: HomeViewModel
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.navigate) private var navigate
    @Environment(\.openMonth) private var openMonth
    @State private var showingSyncToPhotos = false
    private var sync: SyncCoordinator { environment.syncCoordinator }

    var body: some View {
        let month = model.selectedMonth
        let state = model.panelState(for: month)
        let summary = model.summary(for: month)

        MonthPanel(
            month: month,
            state: state,
            wifiOnly: environment.settings.wifiOnly,
            autoRemove: environment.settings.autoDiscard,
            failedCount: summary?.failedCount ?? 0,
            busy: sync.state.busy,
            dimmed: false,
            onPrimary: { primary(state, month) },
            onStartOver: { openMonth(month, source: .immich, from: .fromBeginning) },
            onGrid: { navigate(.grid(month)) },
            onPause: { sync.stop() },
            onClearPicks: { model.clearPicks() },
            onDiscard: { Task { await model.discard(month) } },
            onRecheck: { Task { await sync.recheck(month) } },
            onRecount: { Task { await sync.recount() } },
            markedDone: summary?.markedDoneAt != nil,
            onMarkDone: { Task { await sync.markDone(month) } },
            onReopen: { Task { await sync.reopen(month) } },
            onRetryFailed: { Task { await sync.retryFailed() } },
            onOpenStorage: { navigate(.storage) },
            onOpenConflicts: { navigate(.conflicts) },
            onOpenLog: { navigate(.log) },
            onSyncToPhotos: { showingSyncToPhotos = true }
        )
        .sheet(isPresented: $showingSyncToPhotos) {
            ImmichFavoriteSyncSheet(month: month)
                .environment(environment)
                .preferredColorScheme(environment.settings.appearance.colorScheme)
                .formSheetSizing()
        }
    }

    private func primary(_ state: MonthPanelState, _ month: MonthKey) {
        switch state.primary {
        case .none:
            break
        case .download:
            Task { await sync.download([month]) }
        case .queue:
            Task { await model.queue(month) }
        case .startCulling, .continueCulling, .cullArrived:
            openMonth(month, source: .immich)
        case .pushThenDiscard:
            Task { await model.pushThenDiscard(month) }
        case .discard:
            Task { await model.discard(month) }
        case .downloadPicked:
            Task { await model.downloadPicked() }
        }
    }
}

/// "Connect your Immich": the panel before there is a server.
struct HomeConnectPanel: View {
    var openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Connect your Immich")
                .scaledFont(28, design: .serif)
                .foregroundStyle(Theme.ink)
                .accessibilityIdentifier("home.panel.title")
            Text("FastCulli needs your server address and an API key. Nothing works until then.")
                .scaledFont(14)
                .foregroundStyle(Theme.muted)
                .lineSpacing(2)
                .padding(.top, 8)
                .accessibilityIdentifier("home.panel.sentence")
            Button("Open Settings", action: openSettings)
                .buttonStyle(PrimaryButtonStyle())
                .padding(.top, 16)
                .accessibilityIdentifier("home.connect")
        }
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.panel")
    }
}

/// Everything Home does around its content, the same on the phone and in the iPad sidebar: the
/// first load, the triggers that refresh it, and the two questions it may ask.
struct HomeLifecycle: ViewModifier {
    let model: HomeViewModel
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    private var sync: SyncCoordinator { environment.syncCoordinator }

    func body(content: Content) -> some View {
        @Bindable var push = environment.pushCoordinator

        content
            .refreshable { await model.refresh() }
            .task {
                await environment.pushCoordinator.refresh()
                await model.appear()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await sync.autoSync() } }
            }
            .onChange(of: environment.pushCoordinator.pendingCount) { _, _ in
                Task { await model.refresh() }
            }
            // Trigger: the server answers again. Whatever failed while it was silent runs now.
            .onChange(of: environment.serverHealth.regainedCount) { _, _ in
                Task { await model.serverCameBack() }
            }
            // A tidy up after a push frees space without moving the pending count, so the shelf,
            // the storage line and the panel would otherwise stay as they were.
            .onChange(of: environment.pushCoordinator.tidiedCount) { _, _ in
                Task { await model.refresh() }
            }
            // The network moved: what waits and what runs draws differently on the ribbon.
            .onChange(of: model.waitReason) { _, _ in
                Task { await model.refresh() }
            }
            // A download counts its previews in on the bar and in the panel as they land.
            .onChange(of: sync.state.progress?.done) { _, _ in
                model.refreshForProgress()
            }
            .alert(
                "Really un-favourite \(push.guardStop?.unfavouriteCount ?? 0)?",
                isPresented: Binding(
                    get: { push.guardStop != nil },
                    set: { if !$0 { push.cancelGuard() } }
                ),
                presenting: push.guardStop
            ) { _ in
                Button("Keep them pending", role: .cancel) {
                    environment.pushCoordinator.cancelGuard()
                }
                .accessibilityIdentifier("push.guard.cancel")
                Button("Yes, un-favourite", role: .destructive) {
                    Task { await environment.pushCoordinator.confirmGuard() }
                }
                .accessibilityIdentifier("push.guard.confirm")
            } message: { stop in
                Text(stop.message + " Nothing has been sent yet.")
            }
            .confirmationDialog(
                blockedTitle,
                isPresented: Binding(
                    get: { model.blockedDiscard != nil },
                    set: { if !$0 { model.blockedDiscard = nil } }
                ),
                titleVisibility: .visible,
                presenting: model.blockedDiscard
            ) { blocked in
                Button("Push \(Plural.changes(blocked.pending)), then remove previews") {
                    Task { await model.pushThenDiscard() }
                }
                .accessibilityIdentifier("discard.pushThenDiscard")
                Button("Keep the previews", role: .cancel) {
                    model.blockedDiscard = nil
                }
            } message: { blocked in
                Text("\(MonthText.name(blocked.month)) still holds \(blocked.pending) decision\(blocked.pending == 1 ? "" : "s") that \(blocked.pending == 1 ? "has" : "have") not reached the server. Removing the previews now would not lose them, but you would be culling blind until the push goes through.")
            }
    }

    private var blockedTitle: String {
        model.blockedDiscard.map { "Push before removing \(MonthText.name($0.month))'s previews?" } ?? ""
    }
}

/// The quiet line under the legend. It speaks only when it has something to say: when the phone
/// holds nothing yet, and while a pick is being put together.
struct HomeHint: View {
    let model: HomeViewModel

    var body: some View {
        if let text {
            Text(text)
                .scaledFont(13)
                .foregroundStyle(Theme.muted)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("home.hint")
        }
    }

    private var text: String? {
        if model.isPicking {
            return "Tap more months to add them, tap again to drop one."
        }
        if model.ribbon.columns.contains(where: { $0.isLocal || $0.isArriving }) {
            return nil
        }
        // A month that was culled and then tidied away leaves the phone empty again. Greeting
        // that with "yet" would be wrong, and the panel already offers the month back.
        if model.ribbon.columns.contains(where: { $0.reviewed > 0 }) {
            return nil
        }
        return "Nothing is on this phone yet. Pick a month to start; recent ones first works well. Scroll left for older years."
    }
}

/// The last line on Home: what the previews weigh, what the phone has left, and the one link
/// that removes the finished months' previews.
struct HomeStorageLine: View {
    let model: HomeViewModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(sentence)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("home.storageLine")
            if !model.doneLocalMonths.isEmpty {
                Text("·")
                    .foregroundStyle(Theme.muted)
                    .accessibilityHidden(true)
                Button("Remove previews · \(ByteText.short(model.tidyBytes))") {
                    Task { await model.sync.tidyUp() }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.violetInk)
                .fontWeight(.semibold)
                .accessibilityIdentifier("home.tidy")
            }
            Spacer(minLength: 0)
        }
        .scaledFont(13)
    }

    /// "238 MB on this phone · 41.2 GB free · August is done"
    private var sentence: String {
        let done = model.doneLocalMonths
        guard !done.isEmpty else { return model.storageLine }
        return "\(model.storageLine) · \(Self.doneClause(done))"
    }

    /// One month is named, two are both named, and more than that are counted.
    static func doneClause(_ months: [MonthKey]) -> String {
        let names = months.map(MonthText.name)
        switch names.count {
        case 1: return "\(names[0]) is done"
        case 2: return "\(names[0]) and \(names[1]) are done"
        default: return "\(names.count) months are done"
        }
    }
}
