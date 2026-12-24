import Foundation
import GRDB
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// Runs every job that walks months or moves previews: the automatic look for new photos, the
/// downloads, resuming what a run left queued, re-checks and re-counts, marking a month done,
/// removing previews. Home draws; this does. One instance lives in the environment next to the
/// push coordinator, and every screen that starts a job goes through it.
///
/// Jobs come in two kinds. A network job asks the server, and runs one at a time and only while
/// nothing else runs. A local job (removing previews, tidying up, reopening a month, marking a
/// month done that has already been walked) touches the database rows and the files of its own
/// months and nothing else, so it may run while a network job works on other months. It may not
/// run on the same months: removing a month's previews while that month is coming down would
/// race the download's own writes, and the files would come back as `local` after the removal.
@MainActor
@Observable
final class SyncCoordinator {
    /// What the coordinator needs from the app, so a test can hand it the fake's client, a
    /// network status of its own and background time that never runs out.
    struct Dependencies {
        var database: AppDatabase
        var repository: Repository
        var fileStore: FileStore
        var space: any SpaceProvider
        var dateSource: DateSource
        var settings: SettingsStore
        var network: any NetworkStatusSource
        var backgroundTime: any BackgroundTime
        var makeClient: @MainActor () throws -> ImmichClient
        var isConfigured: @MainActor () -> Bool
        /// False under `-FastCulliNoAutoSync`: nothing downloads unless a test taps for it.
        var automaticRuns: Bool = true
        var keepScreenAwake: @MainActor (Bool) -> Void = { _ in }
        /// nil is the download engine's own back-off; tests pass one that does not sleep.
        var downloadBackoff: (@Sendable (Int) async -> Void)?
    }

    /// Everything a screen draws about the jobs, as one value.
    struct State: Equatable {
        /// What the network job is doing right now ("Checking September…"); nil when none runs.
        var networkActivity: String?
        /// What the local job is doing; nil when none runs.
        var localActivity: String?
        var progress: DownloadEngine.Progress?
        /// The months the running download is for, so their panel and column can show it.
        var downloadingMonths: Set<MonthKey> = []
        /// The newest notice or error a job raised, for the status strip.
        var latestEvent: StatusEvent?
        /// Why the automatic look did not happen, when it is worth saying so.
        var autoSyncNote: String?

        var busy: Bool { networkActivity != nil || localActivity != nil }
        /// The line the progress strip shows while there is no download progress to draw.
        var activity: String? { localActivity ?? networkActivity }
    }

    private(set) var state = State()

    private enum Kind { case network, local }

    /// What a running job works on.
    private enum Claim: Equatable {
        case months(Set<MonthKey>)
        case everything
    }

    /// Why the running download was stopped, so its end is told in the right words.
    private enum StopReason { case pause, backgroundTimeTaken, cellular }

    private var networkClaim: Claim?
    @ObservationIgnored private var stopReason: StopReason?
    /// A resume was refused because a job held the lock. Its trigger fires once (the network
    /// back, the server answering), so the end of that job tries again on its behalf.
    @ObservationIgnored private var resumeWanted = false
    /// What moved `state.autoSyncNote`, so a note about the network goes when the network does.
    @ObservationIgnored private var noteReason: AutoSyncPolicy.Decision?
    /// Recovery runs once per process: Home's root appears again on every pop back to it.
    @ObservationIgnored private var recovered = false
    private var localClaim: Claim?
    @ObservationIgnored private var networkTask: Task<Void, Never>?
    @ObservationIgnored private var localTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [@MainActor () async -> Void] = []

    private let dependencies: Dependencies

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
        dependencies.network.observe { [weak self] old, new in
            self?.networkMoved(from: old, to: new)
        }
    }

    /// Trigger: what kept the previews waiting went away (out of the tunnel, onto Wi-Fi), and
    /// whatever the run left queued continues without anybody tapping Download again. Stepping
    /// onto cellular with previews over Wi-Fi only stops the download where it stands.
    private func networkMoved(from old: NetworkStatus, to new: NetworkStatus) {
        let wifiOnly = dependencies.settings.wifiOnly
        settleNote()
        if ResumePolicy.wait(network: new, wifiOnly: wifiOnly) == .wifi,
           ResumePolicy.wait(network: old, wifiOnly: wifiOnly) != .wifi,
           !state.downloadingMonths.isEmpty {
            stopReason = .cellular
            resumeWanted = false
            networkTask?.cancel()
        }
        guard ResumePolicy.waitLifted(from: old, to: new, wifiOnly: wifiOnly) else { return }
        Task { await self.resume() }
    }

    /// "Previews over Wi-Fi only" was switched. Off on cellular is a way to the server that was
    /// not there a moment ago; on, while a download runs on cellular, stops it.
    func wifiOnlyChanged() {
        let status = dependencies.network.status
        settleNote()
        if dependencies.settings.wifiOnly {
            if ResumePolicy.wait(network: status, wifiOnly: true) == .wifi, !state.downloadingMonths.isEmpty {
                stopReason = .cellular
                resumeWanted = false
                networkTask?.cancel()
            }
        } else if ResumePolicy.wait(network: status, wifiOnly: true) == .wifi {
            Task { await self.resume() }
        }
    }

    /// A note about the network is taken back once its reason no longer holds: nothing else runs
    /// the automatic look when the phone comes out of the tunnel to write a new one.
    private func settleNote() {
        guard let noteReason else { return }
        let status = dependencies.network.status
        let holds: Bool
        switch noteReason {
        case .offline: holds = !status.online
        case .wouldUseCellular: holds = dependencies.settings.wifiOnly && status.expensive
        default: holds = true
        }
        guard !holds else { return }
        state.autoSyncNote = nil
        self.noteReason = nil
    }

    /// Called whenever a job has written something the screens draw: a walked month, a pick, the
    /// end of a run. Home refreshes its summaries here.
    func observe(_ observer: @escaping @MainActor () async -> Void) {
        observers.append(observer)
    }

    /// Whether a job that removes this month's previews could start now. The storage screen
    /// asks, so its buttons are not dead while another month downloads.
    func mayRemovePreviews(of month: MonthKey) -> Bool {
        admits(.local, .months([month]))
    }

    // MARK: - Intents

    /// Anything that was mid-flight when the process died goes back into the queue, and so does
    /// any preview whose file is gone from the disk. A removal of previews the process died in
    /// finishes first, so its copies are not queued to come back. Asks no server.
    ///
    /// Once per process, and under the lock over every month: run while a download works, it
    /// would put that download's own files in flight back in the queue, and run beside a
    /// removal it would finish that removal a second time. It says nothing on screen; a job
    /// that holds the lock just puts it off to the next time Home appears.
    func recover() async {
        guard !recovered, admits(.local, .everything) else { return }
        localClaim = .everything
        var ok = true
        do {
            try await discarder().finishInterruptedDiscards()
        } catch {
            ok = false
        }
        if let engine = try? makeDownloadEngine() {
            do {
                try await engine.recoverInFlight()
                try await engine.reconcileLocal()
            } catch {
                ok = false
            }
        }
        if ok { recovered = true }
        localClaim = nil
        await jobEnded()
    }

    /// Look for new photos on the server by ourselves, so downloading is not a button you have to
    /// remember, then continue whatever an earlier run left queued. Every reason not to look
    /// comes back as a case, and the ones worth saying become the strip's note.
    func autoSync(force: Bool = false) async {
        let settings = dependencies.settings
        let network = dependencies.network.status
        let now = dependencies.dateSource.now()
        let decision = AutoSyncPolicy.decide(
            enabled: settings.autoSync && dependencies.automaticRuns,
            configured: dependencies.isConfigured(),
            busy: !admits(.network, .everything),
            online: network.online,
            expensivePath: network.expensive,
            wifiOnly: settings.wifiOnly,
            lastRunAt: force ? nil : settings.lastAutoSyncAt,
            now: now
        )
        guard decision.runs else {
            state.autoSyncNote = Self.note(for: decision)
            noteReason = state.autoSyncNote == nil ? nil : decision
            await resume()
            return
        }
        state.autoSyncNote = nil
        noteReason = nil
        // The clock is stamped by the look itself once the lock lets it start: a look refused
        // because a job got there first must not count as one for the next fifteen minutes.
        await lookForNewPhotos(stamping: now)
        await resume()
    }

    /// Previews a run left queued, because the app was left and iOS took the time back, the
    /// network went in a tunnel, or the process died, continue on their own the moment there is
    /// a way to the server. Nothing that already landed comes down twice: the queue is only what
    /// is still missing. Separate from the automatic sync, so it runs even when that is turned
    /// off: the user asked for these.
    ///
    /// A month picked while there was no way to the server ("Download 640 photos when online")
    /// was never walked, so it has nothing queued yet: it is walked here first and comes down in
    /// the same run.
    func resume() async {
        let summaries = (try? await dependencies.repository.scopeSummaries()) ?? []
        let unwalked = waitingToStart(summaries)
        let months = summaries.filter { $0.queuedCount > 0 }.map(\.key) + unwalked
        let decision = ResumePolicy.decide(
            enabled: dependencies.automaticRuns,
            configured: dependencies.isConfigured(),
            busy: !admits(.network, .everything),
            queued: months.count,
            network: dependencies.network.status,
            wifiOnly: dependencies.settings.wifiOnly
        )
        guard decision.runs else {
            if decision == .busy { resumeWanted = true }
            return
        }
        await run("Resuming…", .network, on: .months(Set(months)), keepScreenAwake: true) {
            let engine = try self.makeDownloadEngine()
            for month in unwalked.sorted(by: >) {
                try await self.enumerateIfNeeded(month)
            }
            if !unwalked.isEmpty {
                _ = try await engine.enqueue(months: unwalked, includingDiscarded: true)
                await self.changed()
            }
            let targets = await self.fittingMonths(from: months, engine: engine)
            let queued = try await engine.readyCount(months: targets)
            guard queued > 0 else { return }
            await self.dependencies.repository.log(
                .info, "Resuming \(Plural.previews(queued)) left queued by an earlier run"
            )
            self.say("Downloading \(Plural.previews(queued))…")
            let report = await self.runInBackground(engine, months: targets)
            self.tell(report)
        }
    }

    /// When several months are queued and space is tight, resume whichever months fit instead of
    /// refusing the whole batch. Partially downloaded months come first (newest first) so a half-
    /// finished month completes before starting an unstarted one; when none fit, return all months
    /// so the engine reports the storage refusal as usual.
    private func fittingMonths(from months: [MonthKey], engine: DownloadEngine) async -> [MonthKey] {
        let unique = Array(Set(months))
        guard unique.count > 1 else { return unique }
        let samples = (try? await dependencies.repository.sizeSamples()) ?? SizeSamples(
            id: 1, previewCount: 0, previewBytes: 0, thumbnailCount: 0, thumbnailBytes: 0
        )
        let summaries = (try? await dependencies.repository.scopeSummaries()) ?? []
        let localByMonth = Dictionary(uniqueKeysWithValues: summaries.map { ($0.key, $0.localCount) })
        let ordered = unique.sorted { lhs, rhs in
            let lhsPartial = (localByMonth[lhs] ?? 0) > 0
            let rhsPartial = (localByMonth[rhs] ?? 0) > 0
            if lhsPartial != rhsPartial { return lhsPartial }
            return lhs > rhs
        }
        let usable = dependencies.space.usableBytes
        var chosen: [MonthKey] = []
        var usedBytes: Int64 = 0
        for month in ordered {
            let count = (try? await engine.readyCount(months: [month])) ?? 0
            guard count > 0 else { continue }
            let needed = Int64(Estimator.estimate(assetCount: count, samples: samples).bytes)
            if usedBytes + needed <= usable {
                chosen.append(month)
                usedBytes += needed
            }
        }
        return chosen.isEmpty ? ordered : chosen
    }

    /// "Download 288 photos", or a whole pick: pick the months that were never picked, walk the
    /// ones never walked, then bring their previews down in one run. The user asked for these
    /// months, so previews removed earlier come back too. `onPicked` runs once their Scopes are
    /// written, inside the job, so the screen can let go of its pick at the right moment.
    ///
    /// Asked for while the network says no (cellular with previews over Wi-Fi only, say), it is
    /// `queue`: nothing comes down against the user's setting, whichever button asked.
    func download(_ months: [MonthKey], onPicked: (@MainActor () async -> Void)? = nil) async {
        let months = months.sorted(by: >)
        guard !months.isEmpty else { return }
        if ResumePolicy.wait(network: dependencies.network.status, wifiOnly: dependencies.settings.wifiOnly) != nil {
            await queue(months, onPicked: onPicked)
            return
        }
        await run("Preparing…", .network, on: .months(Set(months)), keepScreenAwake: true) {
            try await self.planner().pick(months)
            await onPicked?()
            for month in months.reversed() {
                try await self.enumerateIfNeeded(month)
            }
            try await self.runDownload(months: months)
        }
    }

    /// "Download 640 photos when online": the same request as `download`, made while the network
    /// says no. Nothing waits on a button: the months are picked, whatever is already walked is
    /// queued, and the next way to the server (the network back, the server answering, Wi-Fi)
    /// resumes them. With a way to the server it is simply `download`.
    func queue(_ months: [MonthKey], onPicked: (@MainActor () async -> Void)? = nil) async {
        let months = months.sorted(by: >)
        guard !months.isEmpty else { return }
        guard let wait = ResumePolicy.wait(
            network: dependencies.network.status, wifiOnly: dependencies.settings.wifiOnly
        ) else {
            await download(months, onPicked: onPicked)
            return
        }
        await run("Queuing…", .local, on: .months(Set(months))) {
            try await self.planner().pick(months)
            try await self.markAsked(months)
            await onPicked?()
            // A month walked before (downloaded and removed, say) has its photo list, so its
            // previews can be queued now; one never walked waits for the walk.
            _ = try await self.makeDownloadEngine().enqueue(months: months, includingDiscarded: true)
            let names = months.map(MonthText.long).joined(separator: ", ")
            await self.dependencies.repository.log(
                .info, "\(names) queued: \(Self.waitClause(wait))"
            )
        }
    }

    /// Picked months the next way to the server walks and downloads. The current month is left
    /// to the automatic look when "keep this month fresh" picked it on its own: with automatic
    /// sync off (or `-FastCulliNoAutoSync`), nobody asked for it to come down.
    func waitingToStart(_ summaries: [ScopeSummary]) -> [MonthKey] {
        let current = dependencies.dateSource.currentMonth
        let automatic = dependencies.settings.autoSync && dependencies.automaticRuns
        return summaries
            .filter(\.waitsToStart)
            .filter { $0.key != current || $0.downloadAskedAt != nil || automatic }
            .map(\.key)
    }

    /// Written down on the Scope, so the ask outlives the process.
    private func markAsked(_ months: [MonthKey]) async throws {
        let now = dependencies.dateSource.now()
        try await dependencies.database.writer.write { db in
            try db.execute(
                sql: "UPDATE scope SET downloadAskedAt = COALESCE(downloadAskedAt, ?) WHERE month IN \(months.sqlPlaceholders)",
                arguments: StatementArguments([now]) + months.sqlArguments
            )
        }
    }

    private static func waitClause(_ wait: ResumePolicy.Wait) -> String {
        switch wait {
        case .network: return "it downloads on its own when the network is back"
        case .server: return "it downloads on its own when the server answers"
        case .wifi: return "it downloads on its own on Wi-Fi"
        }
    }

    /// "Re-count the months": walk every month that has a Scope again. Downloads nothing.
    func recount() async {
        await run("Counting…", .network, on: .everything) {
            let repository = self.dependencies.repository
            let enumerator = try self.makeEnumerator()
            let months = try await repository.scopes().map(\.key).sorted(by: >)
            guard !months.isEmpty else { return }
            let runId = try await repository.startRun(kind: .enumerate)
            var total = 0
            var missing = 0
            for month in months {
                self.say("Counting \(MonthText.name(month))…")
                let result = try await enumerator.enumerate(month, runId: runId)
                total += result.seen
                missing += result.markedMissing
                await self.changed()
            }
            try await repository.finishRun(runId, outcome: .succeeded, queued: total, done: total)
            await repository.log(
                .ok,
                "Counted \(total) photo\(total == 1 ? "" : "s") across \(months.count) month\(months.count == 1 ? "" : "s")"
                    + (missing > 0 ? "; \(missing) no longer on the server" : ""),
                runId: runId,
                summary: true
            )
        }
    }

    /// "Re-check": ask the server what changed in this month since the last sync.
    func recheck(_ month: MonthKey) async {
        await run("Re-checking \(MonthText.name(month))…", .network, on: .months([month]), keepScreenAwake: true) {
            let engine = RecheckEngine(
                client: try self.dependencies.makeClient(),
                database: self.dependencies.database,
                repository: self.dependencies.repository,
                dateSource: self.dependencies.dateSource
            )
            let result = try await engine.recheck(
                month, fileStore: self.dependencies.fileStore, space: self.dependencies.space
            )
            await self.changed()
            let name = MonthText.long(month)
            guard result.queued > 0 else {
                self.notice(result.changed == 0
                    ? "\(name): nothing changed on the server."
                    : "\(name): \(result.changed) change\(result.changed == 1 ? "" : "s"), nothing new to download.")
                return
            }
            self.say("Downloading \(result.queued) new preview\(result.queued == 1 ? "" : "s")…")
            let download = try self.makeDownloadEngine()
            let report = await self.runInBackground(download, months: [month])
            if report.outcome == .finished {
                self.notice("\(name): \(result.added) new photo\(result.added == 1 ? "" : "s"), \(report.done) downloaded.")
            } else {
                self.tell(report)
            }
        }
    }

    /// "Retry N failed": the parked files go back into the queue and come down.
    func retryFailed() async {
        await run("Retrying…", .network, on: .everything, keepScreenAwake: true) {
            let engine = try self.makeDownloadEngine()
            let count = try await engine.requeueFailed()
            guard count > 0 else { return }
            await self.dependencies.repository.log(.info, "Retrying \(count) failed download\(count == 1 ? "" : "s")")
            let months = try await self.dependencies.repository.scopes().map(\.key)
            let targets = await self.fittingMonths(from: months, engine: engine)
            let report = await self.runInBackground(engine, months: targets)
            if report.outcome == .finished {
                self.notice("\(report.done) of \(count) retried file\(count == 1 ? "" : "s") came down.")
            } else {
                self.tell(report)
            }
        }
    }

    /// "Mark as done": the month was culled somewhere else, so Immich's hearts stand and every
    /// photo not looked at here counts as passed. Needs the month's photo list, not its previews,
    /// so a month that was never downloaded can be marked too; walking it first makes it a
    /// network job, and a month already walked is a local one.
    func markDone(_ month: MonthKey) async {
        let walked = ((try? await dependencies.repository.scope(month)) ?? nil)?.enumeratedAt != nil
        await run("Marking \(MonthText.name(month)) as done…", walked ? .local : .network, on: .months([month])) {
            try await self.planner().pick([month])
            try await self.enumerateIfNeeded(month)
            let result = try await self.marker().markDone(month)
            let name = MonthText.long(month)
            var line = "\(name) marked as done: \(Plural.photos(result.marked)) counted as looked at"
            if result.dequeued > 0 { line += ", \(Plural.previews(result.dequeued)) no longer queued" }
            await self.dependencies.repository.log(.info, line + ". Nothing changed on Immich.")
            self.notice("\(name) is done. Your hearts on Immich stay as they are.")
        }
    }

    /// "Reopen month": takes back the marks "Mark as done" wrote; what the viewer marked stays.
    func reopen(_ month: MonthKey) async {
        await run("Reopening \(MonthText.name(month))…", .local, on: .months([month])) {
            let result = try await self.marker().reopen(month)
            let name = MonthText.long(month)
            await self.dependencies.repository.log(
                .info, "\(name) reopened: \(Plural.photos(result.marked)) to look at again"
            )
            self.notice("\(name) is open again: \(Plural.photos(result.marked)) to look at.")
        }
    }

    /// One tap to give a month's space back. Blocked while it holds pending Verdicts; the caller
    /// gets `.blocked` and offers the push. nil when the job could not start or failed.
    @discardableResult
    func discard(_ month: MonthKey) async -> DiscardEngine.Outcome? {
        var outcome: DiscardEngine.Outcome?
        await run("Removing \(MonthText.name(month))'s previews…", .local, on: .months([month])) {
            let result = try await self.discarder().discard(month)
            outcome = result
            switch result {
            case .discarded(let bytes, let files):
                self.notice("\(MonthText.long(month)): \(files) preview\(files == 1 ? "" : "s") removed, \(ByteText.short(bytes)) freed.")
            case .blocked:
                break
            case .nothingToDo:
                self.notice("\(MonthText.long(month)) has nothing on this \(DeviceWord.current).")
            }
        }
        return outcome
    }

    /// "Tidy up": every month that is done gives its previews back.
    func tidyUp() async {
        let done = ((try? await dependencies.repository.scopeSummaries()) ?? [])
            .filter { $0.isDone && $0.localCount > 0 }
        let bytes = done.reduce(0) { $0 + $1.bytes }
        await run("Tidying up…", .local, on: .months(Set(done.map(\.key)))) {
            let engine = TidyEngine(repository: self.dependencies.repository, discarder: self.discarder())
            let months = try await engine.tidy()
            self.notice(months.isEmpty
                ? "Nothing is done and waiting."
                : "Previews of \(months.map(MonthText.long).joined(separator: ", ")) removed · \(ByteText.short(bytes)) freed.")
        }
    }

    /// "Pause": the download ends where it stands. What is queued stays queued and continues
    /// at the next way to the server. Only the download: a removal of another month's previews
    /// that runs beside it is not the user's to pause from this month's panel.
    func stop() {
        guard networkTask != nil else { return }
        stopReason = .pause
        resumeWanted = false
        networkTask?.cancel()
    }

    /// "Stop" on the activity line: the job that line describes, and only that one.
    func stopActivity() {
        if state.localActivity != nil {
            localTask?.cancel()
        } else {
            stop()
        }
    }

    /// After a push Immich confirmed: the removals that waited for it, then the tidy up when it
    /// is wanted. A local job like every other removal, so it never meets a download of the
    /// same month; a month a running job works on keeps its request for the next push.
    func removeAfterPush(tidy: Bool) async -> (requested: [MonthKey], tidied: [MonthKey]) {
        let summaries = (try? await dependencies.repository.scopeSummaries()) ?? []
        let requested = summaries.filter { $0.discardRequestedAt != nil }.map(\.key)
        let done = tidy ? summaries.filter { $0.isDone && $0.localCount > 0 }.map(\.key) : []
        let months = Set(requested + done).filter { admits(.local, .months([$0])) }
        guard !months.isEmpty else { return ([], []) }
        var result: (requested: [MonthKey], tidied: [MonthKey]) = ([], [])
        await run("Removing previews…", .local, on: .months(months)) {
            result.requested = try await self.discarder().discardBlockedScopes(only: months)
            if tidy {
                let engine = TidyEngine(repository: self.dependencies.repository, discarder: self.discarder())
                result.tidied = try await engine.tidy(only: months)
            }
        }
        return result
    }

    /// Per-month bytes actually on disk, for the storage screen.
    func storageReport() async -> [(month: MonthKey, bytes: Int)] {
        (try? await discarder().storageReport()) ?? []
    }

    // MARK: - The automatic look

    /// One pass over the months worth looking at — this month when it is kept fresh, and every
    /// month whose previews are here: count what has never been counted, ask for the changes in
    /// the rest, then download whatever that queued. One summary line for the lot.
    private func lookForNewPhotos(stamping now: Date) async {
        let repository = dependencies.repository
        let local = ((try? await repository.scopeSummaries()) ?? []).filter { $0.localCount > 0 }.map(\.key)
        let months = AutoSyncPolicy.months(
            current: dependencies.dateSource.currentMonth,
            keepCurrentMonthFresh: dependencies.settings.keepCurrentMonthFresh,
            local: local
        )
        await run("Looking for new photos…", .network, on: .months(Set(months)), keepScreenAwake: true) {
            self.dependencies.settings.lastAutoSyncAt = now
            let enumerator = try self.makeEnumerator()
            let scopes = try await repository.scopes()
            let lastSync = scopes.reduce(into: [MonthKey: Date]()) { result, scope in
                if let month = MonthKey(scope.month), let at = scope.lastSyncAt { result[month] = at }
            }
            let steps = AutoSyncPolicy.steps(months: months, lastSyncAt: lastSync)
            guard !steps.isEmpty else { return }

            let runId = try await repository.startRun(kind: .recheck)
            var added = 0
            var seen = 0
            for step in steps {
                self.say("Checking \(MonthText.name(step.month))…")
                switch step {
                case .enumerate(let month):
                    let result = try await enumerator.enumerate(month, runId: runId)
                    added += result.added
                    seen += result.seen
                case .recheck(let month, let since):
                    let result = try await enumerator.enumerate(month, updatedAfter: since, runId: runId)
                    added += result.added
                    seen += result.seen
                }
                try await self.stampLastSync(step.month)
                await self.changed()
            }

            let download = try self.makeDownloadEngine()
            let queued = try await download.enqueue(months: months)
            var done = 0
            if queued > 0 {
                self.say("Downloading \(queued) preview\(queued == 1 ? "" : "s")…")
                let report = await self.runInBackground(download, months: months)
                done = report.done
                switch report.outcome {
                case .refusedForStorage, .pausedForStorage:
                    self.fail(report.reason)
                case .failed:
                    self.fail(report.reason ?? "The download run failed.")
                case .finished, .cancelled, .waitingForNetwork:
                    break
                }
            }

            try await repository.finishRun(runId, outcome: .succeeded, queued: queued, done: done)
            await repository.log(
                .ok,
                "Automatic sync: \(seen) checked, \(added) new, \(done) downloaded",
                runId: runId,
                summary: true
            )
            self.notice(added == 0 && queued == 0
                ? "Up to date. Nothing new on the server."
                : "\(added) new photo\(added == 1 ? "" : "s"), \(done) preview\(done == 1 ? "" : "s") downloaded.")
        }
    }

    private static func note(for decision: AutoSyncPolicy.Decision) -> String? {
        switch decision {
        case .run, .busy, .tooSoon, .turnedOff:
            return nil
        case .notConfigured:
            return "Connect to your server to start syncing."
        case .offline:
            return "Offline. Everything already downloaded still works."
        case .wouldUseCellular:
            return "Previews wait for Wi-Fi. Hearts still push on cellular."
        }
    }

    private func stampLastSync(_ month: MonthKey) async throws {
        let now = dependencies.dateSource.now()
        try await dependencies.database.writer.write { db in
            if var scope = try Scope.fetchOne(db, key: month.string) {
                scope.lastSyncAt = now
                try scope.update(db)
            }
        }
    }

    // MARK: - Walking and downloading

    /// A month the app has never walked has no Assets, so there is nothing to queue yet.
    private func enumerateIfNeeded(_ month: MonthKey) async throws {
        let repository = dependencies.repository
        guard let scope = try await repository.scope(month), scope.enumeratedAt == nil else { return }
        say("Counting \(MonthText.name(month))…")
        let enumerator = try makeEnumerator()
        let runId = try await repository.startRun(kind: .enumerate)
        let result = try await enumerator.enumerate(month, runId: runId)
        try await repository.finishRun(runId, outcome: .succeeded, queued: result.seen, done: result.seen)
        try await stampLastSync(month)
        await repository.log(
            .ok,
            "Counted \(MonthText.long(month)): \(result.seen) photo\(result.seen == 1 ? "" : "s")",
            runId: runId,
            summary: true
        )
        await changed()
    }

    /// The user asked for these months, so previews they discarded earlier come back too.
    private func runDownload(months targets: [MonthKey]) async throws {
        let engine = try makeDownloadEngine()
        let queued = try await engine.enqueue(months: targets, includingDiscarded: true)
        await changed()
        guard queued > 0 else {
            notice(targets.count == 1
                ? "\(MonthText.long(targets[0])) is already on this \(DeviceWord.current)."
                : "Everything picked is already on this \(DeviceWord.current).")
            return
        }
        say("Downloading \(queued) preview\(queued == 1 ? "" : "s")…")
        let report = await runInBackground(engine, months: targets)
        tell(report)
    }

    /// Runs the queue for these months with a claim on background time, so leaving the app
    /// does not stop it, and feeds the panel, the ribbon and the system progress as it goes.
    private func runInBackground(_ engine: DownloadEngine, months: [MonthKey]) async -> DownloadEngine.Report {
        state.downloadingMonths = Set(months)
        await changed()
        let title = months.count == 1 ? MonthText.long(months[0]) : "\(months.count) months"
        let queued = (try? await engine.readyCount(months: months)) ?? 0
        let claim = dependencies.backgroundTime.begin(title: title, total: queued) { [weak self] in
            guard let self else { return }
            self.stopReason = .backgroundTimeTaken
            self.resumeWanted = false
            self.networkTask?.cancel()
        }
        let report = await engine.run(months: months) { progress in
            Task { @MainActor in
                self.state.progress = progress
                claim.update(done: progress.done, total: progress.total)
            }
        }
        claim.finish(success: report.outcome == .finished)
        state.progress = nil
        state.downloadingMonths = []
        return report
    }

    /// What a download run ended with, in the panel's words.
    private func tell(_ report: DownloadEngine.Report) {
        switch report.outcome {
        case .finished:
            notice(report.failed > 0
                ? "\(report.done) downloaded, \(report.failed) failed."
                : "\(report.done) preview\(report.done == 1 ? "" : "s") downloaded.")
        case .refusedForStorage, .pausedForStorage:
            fail(report.reason)
        case .cancelled:
            // A download is paused, never stopped: what is left goes on by itself.
            switch stopReason {
            case .backgroundTimeTaken:
                notice("Paused while the app was away. The rest continues when you are back.")
            case .cellular:
                notice("Paused on cellular. The rest comes down on Wi-Fi.")
            case .pause, nil:
                notice("Paused. The rest stays queued and continues on its own.")
            }
        case .waitingForNetwork:
            notice(report.reason)
        case .failed:
            fail(report.reason ?? "The download run failed.")
        }
    }

    // MARK: - The job lock

    private func admits(_ kind: Kind, _ claim: Claim) -> Bool {
        switch kind {
        case .network:
            return networkClaim == nil && localClaim == nil
        case .local:
            guard localClaim == nil else { return false }
            switch (networkClaim, claim) {
            case (nil, _):
                return true
            case (.months(let running)?, .months(let wanted)):
                return running.isDisjoint(with: wanted)
            default:
                // A job over the whole library meets every other one somewhere.
                return false
            }
        }
    }

    /// Runs one job under the lock. A job that cannot start now is refused, not queued: every
    /// trigger comes round again (the app's next foreground, the network's return), and a tap
    /// lands on a screen whose buttons say the app is busy.
    private func run(
        _ label: String,
        _ kind: Kind,
        on claim: Claim,
        keepScreenAwake: Bool = false,
        _ work: @escaping @MainActor () async throws -> Void
    ) async {
        guard admits(kind, claim) else { return }
        switch kind {
        case .network:
            networkClaim = claim
            state.networkActivity = label
        case .local:
            localClaim = claim
            state.localActivity = label
        }
        if keepScreenAwake { dependencies.keepScreenAwake(true) }

        if kind == .network { stopReason = nil }
        let task = Task { @MainActor in
            do {
                try await work()
            } catch is CancellationError {
                // Paused or stopped: the user asked for it, or iOS did. Nothing to show in red.
                await self.dependencies.repository.log(.info, "\(label) stopped")
            } catch {
                let text = Self.describe(error)
                // "Could not reach the server" is the connection banner's line; the red strip
                // does not say it a second time. The log keeps it.
                if !((error as? ImmichError)?.isTransport ?? false) {
                    self.fail(text)
                }
                await self.dependencies.repository.log(.bad, "\(label) failed: \(text)")
            }
        }
        switch kind {
        case .network: networkTask = task
        case .local: localTask = task
        }
        await task.value

        if keepScreenAwake { dependencies.keepScreenAwake(false) }
        switch kind {
        case .network:
            networkTask = nil
            networkClaim = nil
            state.networkActivity = nil
            state.progress = nil
            state.downloadingMonths = []
        case .local:
            localTask = nil
            localClaim = nil
            state.localActivity = nil
        }
        await jobEnded()
        await dependencies.repository.pruneLog()
    }

    /// The lock is free again: the screens redraw, and a resume refused while it was held runs.
    private func jobEnded() async {
        await changed()
        if resumeWanted, admits(.network, .everything) {
            resumeWanted = false
            Task { await self.resume() }
        }
    }

    /// The network job's progress line.
    private func say(_ activity: String) {
        state.networkActivity = activity
    }

    private func notice(_ text: String?) {
        guard let text else { return }
        state.latestEvent = StatusEvent(text: text, tone: .plain, at: dependencies.dateSource.now())
    }

    private func fail(_ text: String?) {
        guard let text else { return }
        state.latestEvent = StatusEvent(text: text, tone: .bad, at: dependencies.dateSource.now())
    }

    private func changed() async {
        for observer in observers { await observer() }
    }

    private static func describe(_ error: any Error) -> String {
        (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: - Engines

    private func marker() -> MonthMarker {
        MonthMarker(database: dependencies.database, dateSource: dependencies.dateSource)
    }

    private func planner() -> MonthPlanner {
        MonthPlanner(database: dependencies.database, dateSource: dependencies.dateSource)
    }

    private func discarder() -> DiscardEngine {
        DiscardEngine(
            database: dependencies.database,
            repository: dependencies.repository,
            fileStore: dependencies.fileStore,
            dateSource: dependencies.dateSource
        )
    }

    private func makeEnumerator() throws -> Enumerator {
        Enumerator(
            client: try dependencies.makeClient(),
            database: dependencies.database,
            repository: dependencies.repository,
            dateSource: dependencies.dateSource
        )
    }

    private func makeDownloadEngine() throws -> DownloadEngine {
        var engine = DownloadEngine(
            client: try dependencies.makeClient(),
            database: dependencies.database,
            repository: dependencies.repository,
            fileStore: dependencies.fileStore,
            space: dependencies.space,
            dateSource: dependencies.dateSource
        )
        if let backoff = dependencies.downloadBackoff { engine.backoff = backoff }
        return engine
    }
}

extension SyncCoordinator.Dependencies {
    /// The app's own wiring: the environment's stores, its clients and its device seams.
    @MainActor
    init(environment: AppEnvironment) {
        self.init(
            database: environment.database,
            repository: environment.repository,
            fileStore: environment.fileStore,
            space: environment.space,
            dateSource: environment.dateSource,
            settings: environment.settings,
            network: environment.network,
            backgroundTime: environment.backgroundTime,
            makeClient: { [unowned environment] in try environment.makeClient() },
            isConfigured: { [unowned environment] in environment.isConfigured },
            automaticRuns: environment.autoSyncEnabled,
            keepScreenAwake: { awake in
                #if canImport(UIKit)
                UIApplication.shared.isIdleTimerDisabled = awake
                #endif
            }
        )
    }
}

/// "phone" or "iPad", for the sentences that say where the previews are.
enum DeviceWord {
    @MainActor static var current: String {
        #if canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "phone"
        #else
        "device"
        #endif
    }
}
