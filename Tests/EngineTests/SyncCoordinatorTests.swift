import XCTest
import GRDB
@testable import FastCulli

/// The jobs Home starts, run through the sync coordinator against the fake: a tunnel and the way
/// out of it, the network rules for resuming, one job at a time, Stop, and "Mark as done" on a
/// month nobody has walked. The network is a status the test sets, and background time never
/// runs out unless the test says so.
final class SyncCoordinatorTests: EngineTestCase {

    private var network: TestNetworkStatus!
    private var background: RecordingBackgroundTime!
    private var settings: SettingsStore!

    /// A month with no Scope, for the download that has to be refused before it writes one.
    private let july = MonthKey(year: 2026, month: 7)

    override func setUpWithError() throws {
        try super.setUpWithError()
        guardAgainstUnjustifiedUnfavourites()
        network = TestNetworkStatus(.wifi)
        background = RecordingBackgroundTime()
        settings = makeSettings()
    }

    private func coordinator() -> SyncCoordinator {
        let server = self.server!
        return SyncCoordinator(dependencies: .init(
            database: database,
            repository: repository,
            fileStore: fileStore,
            space: space,
            dateSource: dateSource,
            settings: settings,
            network: network,
            backgroundTime: background,
            makeClient: { server.makeClient() },
            isConfigured: { true },
            downloadBackoff: { _ in }
        ))
    }

    private func copies(in month: MonthKey) async throws -> [LocalCopy] {
        try await database.writer.read { db in
            try LocalCopy.fetchAll(
                db,
                sql: "SELECT c.* FROM localCopy c JOIN asset a ON a.id = c.assetId WHERE a.scopeMonth = ?",
                arguments: [month.string]
            )
        }
    }

    private func count(_ state: CopyState, in month: MonthKey) async throws -> Int {
        try await copies(in: month).filter { $0.state == state && !$0.failed }.count
    }

    /// Picked, walked and queued, the way a run that never got going leaves a month.
    private func queue(_ month: MonthKey, count: Int) async throws {
        seedAssets(month: month, count: count)
        try await pick([month])
        _ = try await Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).enumerate(month)
        _ = try await DownloadEngine(
            client: client(), database: database, repository: repository,
            fileStore: fileStore, space: space, dateSource: dateSource
        ).enqueue(months: [month])
        server.resetRecording()
    }

    // MARK: - The tunnel

    func testQueuedPreviewsContinueOnTheirOwnWhenTheNetworkComesBack() async throws {
        seedAssets(month: thisMonth, count: 10)
        let sync = coordinator()
        // A few files land, then the train goes underground.
        server.inject(.transportError, forPathContaining: "/thumbnail", after: 8)

        await sync.download([thisMonth])

        // The files that were on the wire when the line went are queued again by the next run.
        let left = try await count(.queued, in: thisMonth) + count(.downloading, in: thisMonth)
        XCTAssertGreaterThan(left, 0, "the tunnel stopped the run short")
        XCTAssertEqual(sync.state.latestEvent?.text.hasPrefix("Waiting for the network"), true)
        XCTAssertFalse(sync.state.busy)

        network.status = .offline
        server.clearInjections()
        server.resetRecording()
        network.status = .wifi

        await waitUntil({
            let local = (try? await self.count(.local, in: self.thisMonth)) ?? 0
            return local == 10 && !sync.state.busy
        }, "the rest came down without anybody tapping Download again")
        XCTAssertEqual(server.requests(matching: "/thumbnail").count, left * 2, "nothing fetched twice")
        XCTAssertEqual(background.finished, [false, true], "each run gave its background time back")
        XCTAssertTrue(sync.state.downloadingMonths.isEmpty)
    }

    func testNothingResumesOfflineOrOnCellularWhilePreviewsWaitForWiFi() async throws {
        try await queue(thisMonth, count: 6)
        let sync = coordinator()

        network.status = .offline
        await sync.resume()
        await sync.autoSync()
        XCTAssertTrue(server.requests.isEmpty, "the train has no network: nothing was asked")
        XCTAssertEqual(sync.state.autoSyncNote, "Offline. Everything already downloaded still works.")

        settings.wifiOnly = true
        network.status = .cellular
        await sync.resume()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(server.requests.isEmpty, "previews over Wi-Fi only: the way back on cellular is no trigger")
        let queued = try await count(.queued, in: thisMonth)
        XCTAssertEqual(queued, 6)

        settings.wifiOnly = false
        await sync.resume()
        let local = try await count(.local, in: thisMonth)
        XCTAssertEqual(local, 6, "with Wi-Fi only off, cellular is fine")
    }

    // MARK: - Asked for offline

    func testAMonthAskedForOfflineIsPickedAndComesDownWhenTheNetworkIsBack() async throws {
        seedAssets(month: july, count: 5)
        network.status = .offline
        let sync = coordinator()

        await sync.queue([july])

        XCTAssertTrue(server.requests.isEmpty, "offline: nothing was asked, nothing failed")
        let scope = try await repository.scope(july)
        XCTAssertNotNil(scope, "the month is picked, so it waits rather than being refused")
        XCTAssertNil(scope?.enumeratedAt, "and it is walked only once there is a server to ask")
        let summaries = try await repository.scopeSummaries()
        XCTAssertEqual(sync.waitingToStart(summaries), [july])

        network.status = .wifi

        await waitUntil({
            let local = (try? await self.count(.local, in: self.july)) ?? 0
            return local == 5 && !sync.state.busy
        }, "the network came back and the month came down without another tap")
    }

    func testAMonthDownloadedBeforeIsQueuedOfflineWithoutAskingTheServer() async throws {
        try await queue(july, count: 3)
        let sync = coordinator()
        await sync.resume()
        let landed = try await count(.local, in: july)
        XCTAssertEqual(landed, 3)
        let removed = try await DiscardEngine(
            database: database, repository: repository, fileStore: fileStore, dateSource: dateSource
        ).discard(july)
        XCTAssertNotEqual(removed, .nothingToDo)
        server.resetRecording()

        network.status = .offline
        await sync.queue([july])

        XCTAssertTrue(server.requests.isEmpty)
        let queued = try await count(.queued, in: july)
        XCTAssertEqual(queued, 3, "its photo list is known, so the previews are queued at once")
    }

    func testAMonthAskedForWithAWayToTheServerSimplyDownloads() async throws {
        seedAssets(month: july, count: 2)
        let sync = coordinator()

        await sync.queue([july])

        let local = try await count(.local, in: july)
        XCTAssertEqual(local, 2)
    }

    func testTheCurrentMonthIsLeftToTheAutomaticLookWhenThatIsOff() async throws {
        try await pick([thisMonth, july])
        let sync = coordinator()

        settings.autoSync = false
        var summaries = try await repository.scopeSummaries()
        XCTAssertEqual(sync.waitingToStart(summaries), [july], "keep-fresh picked this month; nobody asked for it")

        network.status = .offline
        await sync.queue([thisMonth])
        summaries = try await repository.scopeSummaries()
        XCTAssertEqual(Set(sync.waitingToStart(summaries)), [thisMonth, july], "asked for in so many words, it waits too")

        settings.autoSync = false
        let relaunched = coordinator()
        XCTAssertEqual(
            Set(relaunched.waitingToStart(summaries)), [thisMonth, july],
            "the ask is on the Scope, so iOS ending the app overnight does not drop it"
        )

        settings.autoSync = true
        let fresh = coordinator()
        XCTAssertEqual(Set(fresh.waitingToStart(summaries)), [thisMonth, july])
    }

    // MARK: - One job at a time

    func testADownloadAskedForWhileAnotherRunsIsRefusedButOtherMonthsCanBeLetGo() async throws {
        seedAssets(month: thisMonth, count: 6)
        seedAssets(month: lastMonth, count: 4)
        seedAssets(month: july, count: 3)
        let sync = coordinator()
        await sync.download([lastMonth])
        server.inject(.delay(0.3), forPathContaining: "/thumbnail")

        let first = Task { await sync.download([thisMonth]) }
        await waitUntil({ sync.state.downloadingMonths == [self.thisMonth] }, "the first download is running")

        await sync.download([july])
        let refused = try await repository.scope(july)
        XCTAssertNil(refused, "refused before anything was written, not queued behind the first")

        let sameMonth = await sync.discard(thisMonth)
        XCTAssertNil(sameMonth, "removing the previews of the month coming down would race the download")

        await sync.markDone(lastMonth)
        let marked = try await repository.scope(lastMonth)
        XCTAssertNotNil(marked?.markedDoneAt, "a month already walked is marked without waiting")
        let otherMonth = await sync.discard(lastMonth)
        guard case .discarded(_, let files)? = otherMonth else {
            return XCTFail("another month's previews go while the download runs, got \(String(describing: otherMonth))")
        }
        XCTAssertEqual(files, 4)
        XCTAssertEqual(sync.state.downloadingMonths, [thisMonth], "and the download carries on")

        await first.value
        let local = try await count(.local, in: thisMonth)
        XCTAssertEqual(local, 6)
        let julyAfter = try await repository.scope(july)
        XCTAssertNil(julyAfter)
        XCTAssertTrue(server.requests(matching: "/thumbnail").allSatisfy { !$0.path.contains("2026-07") })
    }

    func testStopLeavesTheQueueAsItWas() async throws {
        seedAssets(month: thisMonth, count: 20)
        server.inject(.delay(0.15), forPathContaining: "/thumbnail")
        let sync = coordinator()

        let run = Task { await sync.download([thisMonth]) }
        await waitUntil({ (sync.state.progress?.done ?? 0) >= 2 }, "a few files landed")
        sync.stop()
        await run.value

        XCTAssertFalse(sync.state.busy)
        XCTAssertEqual(
            sync.state.latestEvent?.text, "Paused. The rest stays queued and continues on its own.",
            "Pause in the glossary's word"
        )
        XCTAssertEqual(background.finished, [false])
        let stopped = try await copies(in: thisMonth)
        XCTAssertEqual(stopped.count, 20, "every photo still has its LocalCopy")
        XCTAssertFalse(stopped.contains { $0.failed }, "a stop is nobody's fault: nothing parked")
        XCTAssertGreaterThan(stopped.filter { $0.state != .local }.count, 0, "it stopped before the end")
        XCTAssertFalse(stopped.contains { $0.state == .discarded })

        server.clearInjections()
        await sync.resume()
        let local = try await count(.local, in: thisMonth)
        XCTAssertEqual(local, 20, "the queue was intact, so the next run finishes it")
    }

    func testIOSTakingTheTimeBackIsAStop() async throws {
        seedAssets(month: thisMonth, count: 20)
        server.inject(.delay(0.15), forPathContaining: "/thumbnail")
        let sync = coordinator()

        let run = Task { await sync.download([thisMonth]) }
        await waitUntil({ (sync.state.progress?.done ?? 0) >= 2 }, "a few files landed")
        background.expire()
        await run.value

        XCTAssertEqual(
            sync.state.latestEvent?.text, "Paused while the app was away. The rest continues when you are back."
        )
        let queued = try await count(.queued, in: thisMonth) + count(.downloading, in: thisMonth)
        XCTAssertGreaterThan(queued, 0)
    }

    // MARK: - Wi-Fi only

    func testADownloadAskedForOnCellularWaitsForWiFiAndComesDownThere() async throws {
        seedAssets(month: july, count: 4)
        settings.wifiOnly = true
        network.status = .cellular
        let sync = coordinator()

        await sync.download([july])

        XCTAssertTrue(server.requests(matching: "/thumbnail").isEmpty, "nothing came down against the setting")
        let summaries = try await repository.scopeSummaries()
        XCTAssertEqual(sync.waitingToStart(summaries), [july], "it is queued instead")

        // The train reaches a station with Wi-Fi: online all along, but the wait is gone.
        network.status = .wifi

        await waitUntil({
            let local = (try? await self.count(.local, in: self.july)) ?? 0
            return local == 4 && !sync.state.busy
        }, "Wi-Fi is a way to the server of its own")
    }

    func testSteppingOntoCellularPausesADownloadUntilWiFi() async throws {
        seedAssets(month: thisMonth, count: 20)
        settings.wifiOnly = true
        server.inject(.delay(0.15), forPathContaining: "/thumbnail")
        let sync = coordinator()

        let run = Task { await sync.download([thisMonth]) }
        await waitUntil({ (sync.state.progress?.done ?? 0) >= 2 }, "a few files landed on Wi-Fi")
        network.status = .cellular
        await run.value

        XCTAssertEqual(sync.state.latestEvent?.text, "Paused on cellular. The rest comes down on Wi-Fi.")
        let left = try await count(.queued, in: thisMonth) + count(.downloading, in: thisMonth)
        XCTAssertGreaterThan(left, 0, "it stopped where it stood")

        server.clearInjections()
        network.status = .wifi
        await waitUntil({
            let local = (try? await self.count(.local, in: self.thisMonth)) ?? 0
            return local == 20 && !sync.state.busy
        }, "and went on by itself on Wi-Fi")
    }

    func testTurningWiFiOnlyOffOnCellularLetsTheQueueGo() async throws {
        try await queue(thisMonth, count: 3)
        settings.wifiOnly = true
        network.status = .cellular
        let sync = coordinator()

        settings.wifiOnly = false
        sync.wifiOnlyChanged()

        await waitUntil({
            let local = (try? await self.count(.local, in: self.thisMonth)) ?? 0
            return local == 3 && !sync.state.busy
        }, "the switch is a way to the server too")
    }

    func testTheOfflineNoteGoesWhenTheNetworkComesBack() async throws {
        let sync = coordinator()
        network.status = .offline
        await sync.autoSync()
        XCTAssertEqual(sync.state.autoSyncNote, "Offline. Everything already downloaded still works.")

        network.status = .wifi

        XCTAssertNil(sync.state.autoSyncNote, "it no longer holds, and nothing else would take it back")
    }

    // MARK: - Triggers that land while a job runs

    func testAResumeAskedForWhileAnotherJobRunsHappensWhenThatJobEnds() async throws {
        try await queue(lastMonth, count: 3)
        seedAssets(month: thisMonth, count: 4)
        server.inject(.delay(0.2), forPathContaining: "/thumbnail", times: 8)
        let sync = coordinator()

        let first = Task { await sync.download([thisMonth]) }
        await waitUntil({ sync.state.downloadingMonths == [self.thisMonth] }, "a download is running")
        // The server answers again: its trigger fires once, and the lock is held.
        await sync.resume()
        await first.value

        await waitUntil({
            let local = (try? await self.count(.local, in: self.lastMonth)) ?? 0
            return local == 3 && !sync.state.busy
        }, "the refused resume ran once the lock was free")
    }

    func testALookRefusedBecauseAJobGotThereFirstDoesNotCountAsOne() async throws {
        seedAssets(month: lastMonth, count: 2)
        settings.autoSync = true
        let sync = coordinator()

        // The look is decided, then waits on the database; a download takes the lock meanwhile.
        let look = Task { await sync.autoSync() }
        let download = Task { await sync.download([lastMonth]) }
        await look.value
        await download.value

        XCTAssertNil(settings.lastAutoSyncAt, "the next foreground looks again instead of waiting fifteen minutes")
    }

    func testRecoveryNeverPutsARunningDownloadBackInTheQueue() async throws {
        seedAssets(month: thisMonth, count: 10)
        server.inject(.delay(0.3), forPathContaining: "/thumbnail")
        let sync = coordinator()

        let run = Task { await sync.download([thisMonth]) }
        await waitUntil({
            ((try? await self.count(.downloading, in: self.thisMonth)) ?? 0) > 0
        }, "previews are coming down")
        // Home's root appears again: back from the viewer in the middle of the download.
        await sync.recover()

        let inFlight = try await count(.downloading, in: thisMonth)
        XCTAssertGreaterThan(inFlight, 0, "the download's own files stay in flight")
        sync.stop()
        await run.value
    }

    // MARK: - Mark as done

    func testMarkDoneOnAMonthNeverWalkedWalksItThenMarksItAndDownloadsNothing() async throws {
        seedAssets(month: lastMonth, count: 5, favouriteEvery: 2)
        let sync = coordinator()

        await sync.markDone(lastMonth)

        let scope = try await repository.scope(lastMonth)
        XCTAssertNotNil(scope, "picked on the way")
        XCTAssertNotNil(scope?.enumeratedAt, "walked first")
        XCTAssertNotNil(scope?.markedDoneAt)
        for index in 0..<5 {
            let asset = try await repository.asset(id: "2026-08-0\(index)")
            XCTAssertNotNil(asset?.reviewedAt, "every photo counts as looked at")
        }
        XCTAssertFalse(server.requests(matching: "/api/search/metadata").isEmpty)
        XCTAssertTrue(server.requests(matching: "/thumbnail").isEmpty, "no previews come down")
        XCTAssertTrue(server.favoriteCalls.isEmpty, "nothing changed on Immich")
        XCTAssertEqual(
            sync.state.latestEvent?.text.hasSuffix("is done. Your hearts on Immich stay as they are."), true
        )
        XCTAssertFalse(sync.state.busy)
    }

    // MARK: - Tight storage across multiple months

    func testResumeFinishesAPartialMonthThatFitsWhenAnotherQueuedMonthDoesNot() async throws {
        // Two months queued: `thisMonth` already has 7 of 10 previews here (only 3 left ≈ 840 KB);
        // `lastMonth` has 0 of 50 here (50 left ≈ 14 MB). Give the device ~5 MB usable above the
        // reserve so `thisMonth` fits on its own while the combined 53-photo batch does not.
        try await queue(thisMonth, count: 10)
        try await queue(lastMonth, count: 50)
        // Land 7 previews of `thisMonth` first while plenty of room exists.
        let landedIds = (0..<7).map { String(format: "2026-09-%02d", $0) }
        for id in landedIds {
            try fileStore.write(Data(repeating: 1, count: 40_000), assetId: id, month: thisMonth, size: .preview)
            try fileStore.write(Data(repeating: 2, count: 6_000), assetId: id, month: thisMonth, size: .thumbnail)
        }
        try await database.writer.write { db in
            for id in landedIds {
                try db.execute(
                    sql: "UPDATE localCopy SET state = 'local', previewBytes = 40000, thumbnailBytes = 6000 WHERE assetId = ?",
                    arguments: [id]
                )
            }
        }
        space.freeBytes = space.reserveBytes + 5_000_000

        let sync = coordinator()
        await sync.resume()

        let thisLocal = try await count(.local, in: thisMonth)
        let lastLocal = try await count(.local, in: lastMonth)
        let lastQueued = try await count(.queued, in: lastMonth)
        XCTAssertEqual(thisLocal, 10, "the partial month that fit finished instead of being blocked by the bigger month")
        XCTAssertEqual(lastLocal, 0)
        XCTAssertEqual(lastQueued, 50, "the month that did not fit stayed queued")
    }
}

/// Background time that never runs out on its own: `expire()` is iOS asking for it back.
@MainActor
private final class RecordingBackgroundTime: BackgroundTime {
    /// One entry per claim given back, with whether its run finished.
    private(set) var finished: [Bool] = []
    private var onExpire: (@MainActor () -> Void)?

    func begin(title: String, total: Int, onExpire: @escaping @MainActor () -> Void) -> any BackgroundTimeClaim {
        self.onExpire = onExpire
        return Claim(owner: self)
    }

    func expire() {
        onExpire?()
    }

    @MainActor
    final class Claim: BackgroundTimeClaim {
        private weak var owner: RecordingBackgroundTime?
        private var ended = false

        init(owner: RecordingBackgroundTime) {
            self.owner = owner
        }

        func update(done: Int, total: Int) {}

        func finish(success: Bool) {
            guard !ended else { return }
            ended = true
            owner?.finished.append(success)
        }
    }
}
