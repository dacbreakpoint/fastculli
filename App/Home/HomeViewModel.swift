import Foundation
import Observation
import SwiftUI

/// What Home shows: the ribbon, the selected month, the pick being put together, the panel and
/// the storage line. Reads come from the database, so the screen never has to ask an engine what
/// it is doing, and every job goes to the sync coordinator. One instance lives for the life of
/// the app and is shared with the Storage and Log screens.
@MainActor
@Observable
final class HomeViewModel {
    struct Row: Identifiable, Equatable {
        var summary: ScopeSummary
        var estimate: Estimate

        var id: String { summary.month }
        var month: MonthKey { summary.key }

        var progress: Double {
            let total = max(summary.assetCount, 1)
            return Double(summary.localCount) / Double(total)
        }
    }

    struct Totals: Equatable {
        var onDevice = 0
        var reviewed = 0
        var pendingPush = 0
        var failed = 0
        var conflicts = 0
    }

    /// What the months being picked would cost, and whether they fit.
    struct PickEstimate: Equatable {
        var months: [MonthKey]
        var photos: Int
        var bytes: Int
        var assessment: StorageAssessment

        var isEmpty: Bool { months.isEmpty }
    }

    let environment: AppEnvironment

    private(set) var rows: [Row] = []
    private(set) var summaries: [ScopeSummary] = []
    private(set) var monthCounts: [MonthCount] = []
    private(set) var totals = Totals()
    private(set) var log: [LogEntry] = []
    private(set) var samples = SizeSamples(id: 1, previewCount: 0, previewBytes: 0, thumbnailCount: 0, thumbnailBytes: 0)
    private(set) var counting = false
    /// Home's own errors (a database read, the current month's Scope); each one that lands
    /// becomes the strip's latest event. The jobs' notices live on the sync coordinator.
    private(set) var latestEvent: StatusEvent?
    /// Set when a discard was refused because the month still holds decisions.
    var blockedDiscard: BlockedDiscard?

    /// The ribbon as numbers, rebuilt on every refresh.
    private(set) var ribbon: RibbonModel
    /// The month the panel shows. Follows "the newest month with something to do" until the
    /// user taps a column, then stays where it was put.
    private(set) var selectedMonth: MonthKey
    private var selectedByUser = false

    /// The months being picked, in the order they were tapped. Nothing is downloaded until the
    /// pick is confirmed, and a pick is never a discard.
    private(set) var picked: [MonthKey] = []
    /// True while the ribbon is in picking mode, even before the first month is tapped.
    private(set) var isPicking = false

    struct BlockedDiscard: Identifiable, Equatable {
        var month: MonthKey
        var pending: Int
        var id: String { month.string }
    }

    init(environment: AppEnvironment) {
        self.environment = environment
        let today = environment.dateSource.currentMonth
        self.selectedMonth = today
        self.ribbon = RibbonModel(today: today, summaries: [], counts: [])
        // Every month a job walks, and the start and end of every run, show on the ribbon as
        // they happen rather than when the run is over.
        environment.syncCoordinator.observe { [weak self] in await self?.refresh() }
    }

    /// Runs the jobs; Home only draws what they did.
    var sync: SyncCoordinator { environment.syncCoordinator }

    // MARK: - Derived

    var today: MonthKey { environment.dateSource.currentMonth }

    var columns: [RibbonColumn] { ribbon.columns }

    var totalEstimate: Estimate {
        rows.reduce(Estimate.zero) { $0 + $1.estimate }
    }

    var storage: StorageAssessment {
        StorageAssessment(estimateBytes: totalEstimate.bytes, space: environment.space)
    }

    var previewBytesOnDevice: Int {
        summaries.reduce(0) { $0 + $1.bytes }
    }

    /// "238 MB on this phone · 41.2 GB free", or "Nothing on this phone · 41.2 GB free"
    var storageLine: String {
        let held = previewBytesOnDevice == 0
            ? "Nothing on this \(deviceWord)"
            : "\(ByteText.short(previewBytesOnDevice)) on this \(deviceWord)"
        return "\(held) · \(ByteText.short(storage.freeBytes)) free"
    }

    /// "Since Oct 2024 · 6,196 photos" — how far back the library goes and how big it is.
    var eyebrow: String {
        guard environment.isConfigured else { return "Connect your Immich" }
        if counting { return "Counting your months…" }
        guard ribbon.total > 0 else {
            // Nothing counted and no server to ask: "Counting…" would be a promise nobody keeps.
            return serverUnreachable ? "Your months" : "Counting your months…"
        }
        return "\(Plural.photos(ribbon.total)) · \(Plural.hearts(ribbon.totalHearts))"
    }

    /// The eyebrow split for drawing: the lead in muted, the photo count in violet (nil when there
    /// is no count to accent yet).
    var eyebrowParts: (lead: String, accent: String?) {
        guard environment.isConfigured, !counting, ribbon.total > 0 else {
            return (eyebrow, nil)
        }
        return ("\(Plural.photos(ribbon.total)) · ", Plural.hearts(ribbon.totalHearts))
    }

    /// Months that are fully looked at, pushed, and still holding previews: what "Tidy up" frees.
    var doneLocalMonths: [MonthKey] {
        summaries.filter { $0.isDone && $0.localCount > 0 }.map(\.key).sorted(by: >)
    }

    /// The bytes "Tidy up" would give back.
    var tidyBytes: Int {
        summaries.filter { $0.isDone && $0.localCount > 0 }.reduce(0) { $0 + $1.bytes }
    }

    /// What the pick being put together comes to, and whether it fits.
    var pickEstimate: PickEstimate {
        let photos = picked.reduce(0) { total, month in total + (knownCount(for: month) ?? 0) }
        let bytes = estimateBytes(forPhotos: photos)
        return PickEstimate(
            months: picked,
            photos: photos,
            bytes: bytes,
            assessment: StorageAssessment(estimateBytes: bytes, space: environment.space)
        )
    }

    /// The phone has a network but the server does not answer.
    var serverUnreachable: Bool {
        let status = environment.network.status
        return status.online && status.serverUnreachable
    }

    /// The network's mood for the chip, the sheet behind it and the queue strip.
    var connection: Connection {
        Connection(
            status: environment.network.status,
            wifiOnly: environment.settings.wifiOnly,
            pushing: environment.pushCoordinator.busy,
            syncing: sync.state.networkActivity != nil,
            lastSyncedAt: environment.pushCoordinator.lastSyncedAt
        )
    }

    /// What queued previews wait for right now; nil when the network has nothing against a
    /// download. Read live, so a view that reads it redraws when the network moves.
    var waitReason: ResumePolicy.Wait? {
        guard environment.isConfigured else { return nil }
        return ResumePolicy.wait(network: environment.network.status, wifiOnly: environment.settings.wifiOnly)
    }

    /// The server's name for the sentences that say it does not answer: "photos.home.lan".
    var serverHost: String? {
        (try? ImmichClient.normalize(serverURL: environment.settings.serverURLText))?.host()
    }

    /// Months with previews here, how many and what they weigh: "Ready to cull without a network".
    var onPhone: (months: Int, previews: Int, bytes: Int) {
        let local = summaries.filter { $0.localCount > 0 }
        return (local.count, local.reduce(0) { $0 + $1.localCount }, local.reduce(0) { $0 + $1.bytes })
    }

    /// The months on their way to this phone (or partially downloaded), newest first, as the
    /// panel would put them: "July: 88 of 288 here".
    var arriving: [(month: MonthKey, state: MonthPanelState)] {
        let months = Set(summaries.filter { $0.queuedCount > 0 || $0.isPartiallyLocal }.map(\.key))
            .union(sync.waitingToStart(summaries))
            .union(sync.state.downloadingMonths)
        return months.sorted(by: >).map { ($0, monthState(for: $0)) }
    }

    /// The server answers again after a spell of silence: count what went uncounted and look
    /// for new photos as if the app had just been opened. The attempt that failed had already
    /// stamped the automatic sync's clock, so this one is forced.
    func serverCameBack() async {
        await catchUp(forceSync: true)
    }

    /// This month's Scope, the counts, then the automatic look: what the app does when it comes
    /// back to a server, from Settings, from onboarding or from a spell of silence.
    func catchUp(forceSync: Bool) async {
        await ensureCurrentMonth()
        await ensureCounted()
        await sync.autoSync(force: forceSync)
    }

    var needsCounting: Bool {
        rows.contains { $0.summary.serverCount == nil }
    }

    var canDownload: Bool {
        environment.isConfigured && rows.contains { $0.summary.assetCount > 0 }
    }

    private var deviceWord: String { DeviceWord.current }

    func summary(for month: MonthKey) -> ScopeSummary? {
        summaries.first { $0.month == month.string }
    }

    func estimateBytes(forPhotos count: Int) -> Int {
        Estimator.estimate(assetCount: count, samples: samples).bytes
    }

    /// What the server said about a month, from either place a count lands.
    private func knownCount(for month: MonthKey) -> Int? {
        if let summary = summary(for: month) {
            // The same rule as the ribbon: a 0 the sync wrote onto a month whose photos are
            // right here is not a count.
            if let serverCount = summary.serverCount, serverCount > 0 || summary.assetCount == 0 { return serverCount }
            if summary.assetCount > 0 { return summary.assetCount }
        }
        return monthCounts.first { $0.key == month }?.serverCount
    }

    /// The one primary verb the panel offers, chosen from what the database says. While months
    /// are being picked the panel belongs to the pick, not to a single month.
    func panelState(for month: MonthKey) -> MonthPanelState {
        if isPicking, !picked.isEmpty {
            let estimate = pickEstimate
            return .picking(
                months: estimate.months,
                photos: estimate.photos,
                bytes: estimate.bytes,
                assessment: estimate.assessment
            )
        }
        return monthState(for: month)
    }

    /// The month on its own, whatever is being picked.
    private func monthState(for month: MonthKey) -> MonthPanelState {
        let running = sync.state
        let summary = summary(for: month)
        return MonthPanelState(
            summary: summary,
            count: monthCounts.first { $0.key == month },
            downloading: running.busy && running.downloadingMonths.contains(month),
            wait: waitReason,
            patchy: environment.network.status.patchy,
            asked: summary.map { sync.waitingToStart([$0]).isEmpty == false } ?? false,
            usableBytes: environment.space.usableBytes,
            estimateBytes: { self.estimateBytes(forPhotos: $0) }
        )
    }

    // MARK: - Selection

    func select(_ month: MonthKey) {
        selectedMonth = month
        selectedByUser = true
    }

    /// The newest month that still asks for something; today when nothing does.
    private func defaultSelection() -> MonthKey {
        for column in ribbon.columns.reversed() {
            if panelState(for: column.month).asksForSomething { return column.month }
        }
        // Nothing asks: the newest month that has photos at all, not an empty current month.
        return ribbon.columns.last { ($0.total ?? 0) > 0 }?.month ?? today
    }

    // MARK: - Picking months

    /// Long-press on the ribbon, or onboarding: start putting a pick together.
    func pick(_ month: MonthKey) {
        isPicking = true
        guard !picked.contains(month) else { return }
        picked.append(month)
        rebuildRibbon()
    }

    /// A tap while picking: in, or back out again. Dropping the last month ends the pick, so
    /// the ribbon goes back to selecting instead of leaving the panel without its "Clear".
    func togglePick(_ month: MonthKey) {
        if let index = picked.firstIndex(of: month) {
            picked.remove(at: index)
            isPicking = !picked.isEmpty
        } else {
            picked.append(month)
            isPicking = true
        }
        rebuildRibbon()
    }

    func clearPicks() {
        picked = []
        isPicking = false
        rebuildRibbon()
    }

    /// "Download 640 photos when online": the month is picked now and comes down on its own once
    /// the network allows. Nothing is refused and nothing fails.
    func queue(_ month: MonthKey) async {
        await sync.queue([month])
        await refresh()
    }

    /// "Download 3 months": write the Scopes, then walk and download them in one run. The pick
    /// lets go once the Scopes are there, and the panel moves to the newest month of it.
    func downloadPicked() async {
        let months = picked.sorted(by: >)
        guard let newest = months.first else { return }
        await sync.download(months) {
            self.clearPicks()
            self.select(newest)
            await self.refresh()
        }
    }

    // MARK: - Lifecycle

    func appear() async {
        await sync.recover()
        await catchUp(forceSync: false)
    }

    /// "Keep this month fresh": today's month is picked on its own, so new photos have a Scope
    /// to land in before anybody taps anything.
    func ensureCurrentMonth() async {
        // Before there is a server there is nothing to keep fresh, and a Scope written now
        // would show as a picked month under "Connect your Immich".
        guard environment.isConfigured else {
            await refresh()
            return
        }
        do {
            let added = try await planner().ensureCurrentMonth(
                keepFresh: environment.settings.keepCurrentMonthFresh
            )
            if added {
                await environment.repository.log(
                    .info,
                    "\(MonthText.long(today)) is picked on its own: this month stays fresh"
                )
            }
        } catch {
            fail(describe(error))
        }
        await refresh()
    }

    /// Count whatever the ribbon cannot draw yet: every month from the first photo on the server
    /// to today, plus any picked month nobody has counted. Runs regardless of
    /// `-FastCulliNoAutoSync`, which only suppresses downloads; a count is one small request per
    /// month, once a day.
    func ensureCounted() async {
        guard environment.isConfigured, environment.autoCountEnabled, !counting else { return }
        counting = true
        defer { counting = false }
        do {
            let counter = MonthCounter(
                client: try environment.makeClient(),
                repository: environment.repository,
                dateSource: environment.dateSource
            )
            let report = try await counter.run(online: environment.network.status.online)
            if !report.counted.isEmpty || !report.scopesFilled.isEmpty {
                await refresh()
            }
        } catch {
            // A failed count is not worth a red strip: the ribbon draws hollow columns and the
            // next appear tries again.
            await environment.repository.log(.warn, "Counting the months failed: \(describe(error))")
        }
    }

    // MARK: - Reading the database

    /// Reads everything Home draws from the database. Calls that land while one is running are
    /// folded into a single follow-up, so a burst of changes costs two reads, not a dozen.
    func refresh() async {
        if refreshing {
            refreshWanted = true
            return
        }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshWanted = false
            await readEverything()
        } while refreshWanted
    }

    /// While a download runs, the panel and the ribbon count the previews in: a refresh at most
    /// every couple of seconds, so Home under the viewer does not re-read on every file.
    func refreshForProgress() {
        let now = Date()
        guard now.timeIntervalSince(lastProgressRefresh) >= 2 else { return }
        lastProgressRefresh = now
        Task { await refresh() }
    }

    private var lastProgressRefresh = Date.distantPast
    private var refreshing = false
    private var refreshWanted = false
    /// The database has answered at least once: Home draws its content instead of its skeleton.
    private(set) var hasLoaded = false
    /// The log screen has its rows; before that it draws a skeleton, not "Nothing logged yet".
    private(set) var logLoaded = false

    private func readEverything() async {
        defer { hasLoaded = true }
        do {
            let fetched = try await environment.repository.scopeSummaries()
            samples = try await environment.repository.sizeSamples()
            monthCounts = try await environment.repository.monthCounts()
            summaries = fetched
            rows = fetched.map {
                Row(summary: $0, estimate: Estimator.estimate(assetCount: $0.countForEstimate, samples: samples))
            }
            totals = fetched.reduce(into: Totals()) { totals, summary in
                totals.onDevice += summary.localCount
                totals.reviewed += summary.reviewedCount
                totals.pendingPush += summary.pendingCount
                totals.failed += summary.failedCount
                totals.conflicts += summary.conflictCount
            }
            rebuildRibbon()
            await environment.pushCoordinator.refreshTimes()
            if !selectedByUser || ribbon.column(for: selectedMonth) == nil {
                selectedMonth = defaultSelection()
                selectedByUser = false
            }
        } catch {
            fail(describe(error))
        }
    }

    /// The ribbon depends on three things the database does not know about: what is
    /// downloading right now, what waits for the network, and what is being picked.
    private func rebuildRibbon() {
        var waiting: Set<MonthKey> = []
        var downloading = sync.state.downloadingMonths
        if waitReason != nil {
            // The run in flight is about to stop; its months already wait.
            waiting = Set(summaries.filter { $0.queuedCount > 0 }.map(\.key))
                .union(sync.waitingToStart(summaries))
                .union(downloading)
            downloading = []
        }
        ribbon = RibbonModel(
            today: today,
            summaries: summaries,
            counts: monthCounts,
            downloading: downloading,
            waiting: waiting,
            picked: picked
        )
    }

    // MARK: - The log

    /// The log screen's rows. Read only when that screen asks, not on every Home refresh: two
    /// hundred rows nobody is looking at were part of the cost of each refresh.
    func loadLog() async {
        log = (try? await environment.repository.recentLog(limit: 200)) ?? log
        logLoaded = true
    }

    /// "Share log": the whole bounded log as plain text.
    func logText() -> String {
        let formatter = ISO8601DateFormatter()
        let header = "FastCulli log: \(log.count) entries, newest first\n"
        return header + log.map { entry in
            let stamp = formatter.string(from: entry.at)
            let asset = entry.assetId.map { " [\($0)]" } ?? ""
            return "\(stamp)  \(entry.level.rawValue.uppercased())\(asset)  \(entry.message)"
        }.joined(separator: "\n")
    }

    // MARK: - Removing previews

    /// One tap to give a month's space back. Blocked while it holds pending verdicts, and then
    /// the screen asks whether to push first.
    func discard(_ month: MonthKey) async {
        if case .blocked(let pending) = await sync.discard(month) {
            blockedDiscard = BlockedDiscard(month: month, pending: pending)
        }
    }

    /// The primary action offered when a discard is blocked.
    func pushThenDiscard() async {
        guard let blocked = blockedDiscard else { return }
        blockedDiscard = nil
        await pushThenDiscard(blocked.month)
    }

    /// The panel's "Push 12, then remove previews": the Verdicts go to Immich, and the month follows.
    /// When tidying up is on, the push has already taken the previews, and saying the month
    /// "has nothing on this phone" would talk past what just happened.
    func pushThenDiscard(_ month: MonthKey) async {
        await environment.pushCoordinator.push()
        guard environment.pushCoordinator.guardStop == nil else { return }
        await refresh()
        guard (summary(for: month)?.localCount ?? 0) > 0 else { return }
        await discard(month)
    }

    // MARK: - Plumbing

    private func planner() -> MonthPlanner {
        MonthPlanner(database: environment.database, dateSource: environment.dateSource)
    }

    private func fail(_ text: String) {
        latestEvent = StatusEvent(text: text, tone: .bad, at: environment.dateSource.now())
    }

    private func describe(_ error: any Error) -> String {
        (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
