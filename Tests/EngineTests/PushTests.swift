import XCTest
import GRDB
@testable import FastCulli

/// The push walkthroughs from the logic prototype, run against the fake Immich with real GRDB.
/// Every test here also carries the two safety checks: the fake fails the test if a forbidden
/// endpoint is touched (`EngineTestCase.tearDown`) and if an un-favourite is ever sent for an id
/// with no local `notFavourite` Verdict.
final class PushTests: EngineTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        guardAgainstUnjustifiedUnfavourites()
    }

    // MARK: - Setup helpers

    private func pushEngine(batchSize: Int = 200, previewsOverCellular: Bool = true) -> PushEngine {
        PushEngine(
            client: client(previewsOverCellular: previewsOverCellular),
            database: database,
            repository: repository,
            dateSource: dateSource,
            batchSize: batchSize
        )
    }

    private func downloadEngine() -> DownloadEngine {
        DownloadEngine(
            client: client(),
            database: database,
            repository: repository,
            fileStore: fileStore,
            space: space,
            dateSource: dateSource,
            backoff: { _ in }
        )
    }

    /// Enumerate and download `count` photos of `month`, so every Asset has a `favoriteAtSync`.
    @discardableResult
    private func sync(months: [MonthKey], count: Int, favouriteEvery: Int? = nil) async throws -> [MonthKey] {
        for month in months {
            seedAssets(month: month, count: count, favouriteEvery: favouriteEvery)
        }
        try await pick(months)
        let enumerator = Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        )
        for month in months {
            _ = try await enumerator.enumerate(month)
        }
        let engine = downloadEngine()
        _ = try await engine.enqueue(months: months)
        _ = await engine.run(months: months)
        return months
    }

    private func decide(_ id: String, _ value: VerdictValue) async throws {
        let stamp = now
        try await database.writer.write { db in
            try Verdict(assetId: id, value: value, decidedAt: stamp, push: .pending).save(db)
        }
    }

    // MARK: - The shape of a push

    func testFavouritesAndUnFavouritesGoAsTwoSeparateCallsWithOnlyJudgedIds() async throws {
        try await sync(months: [thisMonth], count: 6, favouriteEvery: 3)
        try await decide("2026-09-01", .favourite)
        try await decide("2026-09-02", .favourite)
        try await decide("2026-09-00", .notFavourite) // a server favourite, deliberately dropped
        server.resetRecording()

        let report = await pushEngine().push(months: [thisMonth], confirmedUnfavourites: true)

        XCTAssertEqual(report.outcome, .pushed)
        XCTAssertEqual(report.favourited, 2)
        XCTAssertEqual(report.unfavourited, 1)

        let calls = server.favoriteCalls
        XCTAssertEqual(calls.count, 2, "exactly two calls")
        XCTAssertEqual(calls[0].isFavorite, true)
        XCTAssertEqual(Set(calls[0].ids), ["2026-09-01", "2026-09-02"])
        XCTAssertEqual(calls[1].isFavorite, false)
        XCTAssertEqual(calls[1].ids, ["2026-09-00"])

        for call in calls {
            XCTAssertFalse(
                Set(call.ids).contains("2026-09-03"),
                "an id with no Verdict must never appear in a push"
            )
        }
        XCTAssertEqual(server.favorite(id: "2026-09-03"), true, "and its server flag is untouched")
    }

    func testEveryPushedVerdictEndsUpMarkedPushed() async throws {
        try await sync(months: [thisMonth], count: 4)
        try await decide("2026-09-01", .favourite)

        _ = await pushEngine().push(months: [thisMonth])

        let verdict = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertEqual(verdict?.push, .pushed)
        let asset = try await repository.asset(id: "2026-09-01")
        XCTAssertEqual(asset?.serverFavorite, true)
        XCTAssertEqual(asset?.favoriteAtSync, true, "the snapshot moves with the push, so the next push sees no conflict")
    }

    func testHeartsPushOverCellularEvenWithPreviewsOverWiFiOnly() async throws {
        try await sync(months: [thisMonth], count: 3)
        try await decide("2026-09-01", .favourite)
        server.resetRecording()

        let report = await pushEngine(previewsOverCellular: false).push(months: [thisMonth])

        XCTAssertEqual(report.outcome, .pushed)
        let requests = server.requests
        XCTAssertFalse(requests.isEmpty)
        XCTAssertTrue(
            requests.allSatisfy(\.allowsCellularAccess),
            "the push and its re-read go over whatever network there is; only previews wait for Wi-Fi"
        )
    }

    // MARK: - A bad line

    func testAPushThatLandedButLostItsAnswerIsConfirmedNextTimeWithoutSendingAgain() async throws {
        try await sync(months: [thisMonth], count: 4)
        try await decide("2026-09-01", .favourite)
        server.inject(.applyThenDrop, forPathContaining: "/api/assets", method: "PUT", times: 1)

        let first = await pushEngine().push(months: [thisMonth])
        XCTAssertEqual(first.outcome, .failed)
        XCTAssertEqual(server.favorite(id: "2026-09-01"), true, "the heart reached Immich")
        let stillPending = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertEqual(stillPending?.push, .pending, "nothing written down on a maybe")

        let callsBefore = server.favoriteCalls.count
        let second = await pushEngine().push(months: [thisMonth])

        XCTAssertEqual(second.outcome, .pushed)
        XCTAssertEqual(server.favoriteCalls.count, callsBefore, "the read showed it is there: no second PUT")
        let verdict = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertEqual(verdict?.push, .pushed)
        XCTAssertEqual(second.conflicts, 0)
    }

    func testTheLineDroppingAfterThePutLeavesChangesPendingWithOneQuietLine() async throws {
        try await sync(months: [thisMonth], count: 8)
        let ids = (0..<8).map { String(format: "2026-09-%02d", $0) }
        for id in ids { try await decide(id, .favourite) }
        // The eight reads before the push get through; every read after it does not.
        server.inject(.transportError, forPathContaining: "/api/assets/", method: "GET", after: 8)
        server.resetRecording()

        var engine = pushEngine()
        engine.readConcurrency = 2
        let report = await engine.push(months: [thisMonth])

        XCTAssertEqual(report.outcome, .pushed)
        XCTAssertEqual(report.unverified, 8)
        XCTAssertEqual(report.mismatches, 0)
        let pending = try await engine.pendingVerdicts()
        XCTAssertEqual(pending.count, 8, "not confirmed, so not written down")
        let lines = try await repository.recentLog().filter { $0.runId == report.runId }
        XCTAssertFalse(lines.contains { $0.level == .bad }, "no red line per photo")
        let reads = server.requests(matching: "/api/assets/").filter { $0.method == "GET" }.count
        XCTAssertLessThanOrEqual(
            reads, 8 + 2 * 2,
            "after the first dropped connection no new read starts (URLSession may retry a lost GET once)"
        )

        server.clearInjections()
        let callsBefore = server.favoriteCalls.count
        let next = await engine.push(months: [thisMonth])
        XCTAssertEqual(next.outcome, .pushed)
        XCTAssertEqual(server.favoriteCalls.count, callsBefore, "confirmed from the read, not sent again")
        let left = try await engine.pendingVerdicts()
        XCTAssertTrue(left.isEmpty)
    }

    func testAHeartTakenBackWhileThePushIsOutIsNotLostAndTheRestIsWrittenDown() async throws {
        try await sync(months: [thisMonth], count: 4)
        try await decide("2026-09-01", .favourite)
        try await decide("2026-09-02", .favourite)
        let database = database!
        server.checkFavoriteUpdates { _, _ in
            // The thumb on the undo zone, while the PUT is on its way.
            _ = try? database.writer.write { db in try Verdict.deleteOne(db, key: "2026-09-01") }
        }

        let report = await pushEngine().push(months: [thisMonth])

        XCTAssertEqual(report.outcome, .pushed)
        let kept = try await repository.verdict(assetId: "2026-09-02")
        XCTAssertEqual(kept?.push, .pushed)
        let takenBack = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertNil(takenBack, "the undo is not overwritten")
        let asset = try await repository.asset(id: "2026-09-01")
        XCTAssertEqual(asset?.serverFavorite, true, "the screen says what Immich holds")
        let lines = try await repository.recentLog()
        XCTAssertTrue(lines.contains { $0.assetId == "2026-09-01" && $0.message.contains("took back") })
    }

    func testAVerdictChangedWhileThePushIsOutStaysPendingForTheNextOne() async throws {
        try await sync(months: [thisMonth], count: 4)
        try await decide("2026-09-01", .favourite)
        let database = database!
        let later = now.addingTimeInterval(5)
        server.checkFavoriteUpdates { _, _ in
            _ = try? database.writer.write { db in
                try Verdict(assetId: "2026-09-01", value: .notFavourite, decidedAt: later, push: .pending).save(db)
            }
        }

        _ = await pushEngine().push(months: [thisMonth], confirmedUnfavourites: true)

        let verdict = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertEqual(verdict?.value, .notFavourite)
        XCTAssertEqual(verdict?.push, .pending, "the newer decision travels next time")
    }

    func testAnUndoWhileThePushIsOutNeverLeavesAVerdictClaimingWhatImmichDoesNotHold() async throws {
        try await sync(months: [thisMonth], count: 4)
        // An earlier Session took the heart off and Immich has it that way.
        let earlier = now.addingTimeInterval(-3_600)
        try await database.writer.write { db in
            try Verdict(assetId: "2026-09-01", value: .notFavourite, decidedAt: earlier, push: .pushed).save(db)
        }
        // This Session hearts it, and the push carries the heart.
        let entry = try await verdictBook.record(.favourite, for: "2026-09-01")
        let book = verdictBook!
        server.checkFavoriteUpdates { _, isFavorite in
            guard isFavorite else { return }
            // The thumb on Undo while the PUT is on its way: the old Verdict goes back as it was.
            let undone = DispatchSemaphore(value: 0)
            Task {
                _ = try? await book.undo(entry)
                undone.signal()
            }
            undone.wait()
        }

        _ = await pushEngine().push(months: [thisMonth])

        let after = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertEqual(after?.value, .notFavourite, "the undo stands")
        XCTAssertEqual(after?.push, .pending, "Immich holds the heart, so the removal has to travel again")
        XCTAssertEqual(server.favorite(id: "2026-09-01"), true)

        guardAgainstUnjustifiedUnfavourites()
        _ = await pushEngine().push(months: [thisMonth], confirmedUnfavourites: true)

        XCTAssertEqual(server.favoriteCalls.last?.isFavorite, false)
        XCTAssertEqual(server.favorite(id: "2026-09-01"), false, "Immich ends up with what the user left")
        let settled = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertEqual(settled?.push, .pushed)
    }

    func testNothingPendingIsANoOpWithNoRequests() async throws {
        try await sync(months: [thisMonth], count: 3)
        server.resetRecording()

        let report = await pushEngine().push(months: [thisMonth])

        XCTAssertEqual(report.outcome, .nothingToDo)
        XCTAssertTrue(server.favoriteCalls.isEmpty)
    }

    func testLargeRunsAreSplitIntoBatches() async throws {
        try await sync(months: [thisMonth], count: 250)
        for index in 0..<250 {
            try await decide("2026-09-\(String(format: "%02d", index))", .favourite)
        }
        server.resetRecording()

        let report = await pushEngine(batchSize: 100).push(months: [thisMonth])

        XCTAssertEqual(report.favourited, 250)
        XCTAssertEqual(server.favoriteCalls.count, 3, "250 ids at 100 per call")
        XCTAssertEqual(server.favoriteCalls.map(\.ids.count), [100, 100, 50])
        XCTAssertTrue(server.favoriteCalls.allSatisfy(\.isFavorite))
    }

    // MARK: - Walkthrough: server changed meanwhile

    func testAServerChangeThatAgreesWithYouIsNotAConflictAndAnUnjudgedPhotoIsUntouched() async throws {
        try await sync(months: [thisMonth], count: 5, favouriteEvery: 5)
        // 2026-09-00 is a server favourite; you never gave it a verdict.
        try await decide("2026-09-02", .favourite)

        // Meanwhile, in the Immich app: the old favourite is dropped, and your photo is favourited.
        server.serverChange(id: "2026-09-00", isFavorite: false, at: now)
        server.serverChange(id: "2026-09-02", isFavorite: true, at: now)
        server.resetRecording()

        let report = await pushEngine().push(months: [thisMonth])

        XCTAssertEqual(report.conflicts, 0, "the server and you agree about 2026-09-02")
        let verdict = try await repository.verdict(assetId: "2026-09-02")
        XCTAssertEqual(verdict?.push, .pushed)

        XCTAssertTrue(
            server.favoriteCalls.isEmpty,
            "no un-favourite call at all, and the heart Immich already holds is not sent again"
        )
        XCTAssertEqual(server.favorite(id: "2026-09-00"), false, "the server's own change stands")
    }

    func testADisagreementSinceDownloadIsAConflictResolvedLocalWinsAndLogged() async throws {
        try await sync(months: [thisMonth], count: 5)
        try await decide("2026-09-01", .favourite)
        // Someone favourited it and then un-favourited it again — the flag moved, and now says no.
        server.serverChange(id: "2026-09-01", isFavorite: true, at: now)
        try await database.writer.write { db in
            // Simulate the download-time snapshot having been true while the server now says false.
            try db.execute(sql: "UPDATE asset SET favoriteAtSync = 1 WHERE id = '2026-09-01'")
        }
        server.serverChange(id: "2026-09-01", isFavorite: false, at: now)

        let report = await pushEngine().push(months: [thisMonth])

        XCTAssertEqual(report.conflicts, 1)
        let verdict = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertEqual(verdict?.push, .conflict)
        XCTAssertEqual(server.favorite(id: "2026-09-01"), true, "local wins: the push went through")

        let log = try await repository.recentLog()
        let line = try XCTUnwrap(log.first { $0.message.contains("Conflict on 2026-09-01") })
        XCTAssertTrue(line.message.contains("the server said not favourite"))
        XCTAssertTrue(line.message.contains("you said favourite"))
        XCTAssertEqual(line.assetId, "2026-09-01")
    }

    // MARK: - Walkthrough: undo onto an old favourite, then a deliberate un-favourite

    func testADeliberateUnFavouriteOfAnOldServerFavouriteIsTheOnlyWayOneGetsCleared() async throws {
        try await sync(months: [thisMonth], count: 4, favouriteEvery: 4)
        XCTAssertEqual(server.favorite(id: "2026-09-00"), true)

        // Walk past it and tap favourite: the reducer makes that a no-op, so nothing is pending.
        var state = CullState(photos: [CullPhoto(id: "2026-09-00", serverFavourite: true)])
        _ = CullReducer.reduce(&state, .favouriteAndNext)
        _ = CullReducer.reduce(&state, .undo)
        XCTAssertNil(state.photos[0].verdict)

        var report = await pushEngine().push(months: [thisMonth])
        XCTAssertEqual(report.outcome, .nothingToDo)
        XCTAssertEqual(server.favorite(id: "2026-09-00"), true, "untouched by walking past it")

        // Now the long-press.
        _ = CullReducer.reduce(&state, .toggleFavourite)
        XCTAssertEqual(state.photos[0].verdict, .notFavourite)
        try await decide("2026-09-00", .notFavourite)

        report = await pushEngine().push(months: [thisMonth], confirmedUnfavourites: true)
        XCTAssertEqual(report.unfavourited, 1)
        XCTAssertEqual(server.favorite(id: "2026-09-00"), false)
    }

    // MARK: - Walkthrough: the mass un-favourite guard

    func testTheGuardStopsTheWholePushAndSendsNothing() async throws {
        try await sync(months: [thisMonth, lastMonth], count: 10, favouriteEvery: 2)
        for id in ["2026-09-00", "2026-09-02", "2026-09-04", "2026-09-06"] {
            try await decide(id, .notFavourite)
        }
        try await decide("2026-09-01", .favourite)
        server.resetRecording()

        let report = await pushEngine().push(months: [thisMonth, lastMonth])

        XCTAssertEqual(report.outcome, .stoppedByGuard)
        let stop = try XCTUnwrap(report.guardStop)
        XCTAssertEqual(stop.unfavouriteCount, 4)
        XCTAssertEqual(stop.serverFavouritesKnown, 10, "five per month")
        XCTAssertEqual(stop.threshold, 1, "ceil(0.10 × 10) = 1")

        XCTAssertTrue(server.favoriteCalls.isEmpty, "not even the favourites were sent")
        let verdicts = try await database.writer.read { db in try Verdict.fetchAll(db) }
        XCTAssertTrue(verdicts.allSatisfy { $0.push == .pending }, "cancelling keeps everything pending")

        let log = try await repository.recentLog()
        XCTAssertTrue(log.contains { $0.message.contains("Push guard") && $0.message.contains("Nothing was sent") })
    }

    func testConfirmingTheGuardSendsTheSamePush() async throws {
        try await sync(months: [thisMonth], count: 10, favouriteEvery: 2)
        for id in ["2026-09-00", "2026-09-02", "2026-09-04"] {
            try await decide(id, .notFavourite)
        }

        let stopped = await pushEngine().push(months: [thisMonth])
        XCTAssertEqual(stopped.outcome, .stoppedByGuard)
        let report = await pushEngine().push(months: [thisMonth], confirmedUnfavourites: true)

        XCTAssertEqual(report.outcome, .pushed)
        XCTAssertEqual(report.unfavourited, 3)
        for id in ["2026-09-00", "2026-09-02", "2026-09-04"] {
            XCTAssertEqual(server.favorite(id: id), false, id)
        }
    }

    func testTheGuardLeavesASmallDeliberateUnFavouriteAlone() async throws {
        try await sync(months: [thisMonth], count: 40, favouriteEvery: 2)
        // 20 server favourites → threshold = min(20, ceil(2.0)) = 2.
        try await decide("2026-09-00", .notFavourite)
        try await decide("2026-09-02", .notFavourite)

        let report = await pushEngine().push(months: [thisMonth])

        XCTAssertEqual(report.outcome, .pushed, "two is not more than the threshold of two")
        XCTAssertEqual(report.unfavourited, 2)
    }

    func testTheGuardFormula() {
        XCTAssertEqual(PushEngine.guardThreshold(serverFavouritesKnown: 0), 1)
        XCTAssertEqual(PushEngine.guardThreshold(serverFavouritesKnown: 1), 1)
        XCTAssertEqual(PushEngine.guardThreshold(serverFavouritesKnown: 10), 1)
        XCTAssertEqual(PushEngine.guardThreshold(serverFavouritesKnown: 11), 2)
        XCTAssertEqual(PushEngine.guardThreshold(serverFavouritesKnown: 150), 15)
        XCTAssertEqual(PushEngine.guardThreshold(serverFavouritesKnown: 2_000), 20, "capped at 20")
    }

    // MARK: - Post-push verification

    func testTheAppReReadsWhatItPushedAndLogsWhatTheServerDidNotStore() async throws {
        try await sync(months: [thisMonth], count: 3)
        try await decide("2026-09-01", .favourite)

        // The bulk update is swallowed: the server answers 204 but changes nothing.
        server.inject(.status(204), forPathContaining: "/api/assets", method: "PUT", exactPath: true, times: 1)
        let report = await pushEngine().push(months: [thisMonth])

        XCTAssertEqual(report.mismatches, 1)
        XCTAssertEqual(server.favorite(id: "2026-09-01"), false, "the server really did not store it")

        let log = try await repository.recentLog()
        XCTAssertTrue(log.contains { $0.message.contains("After the push the server still says 2026-09-01") })
        let summary = try XCTUnwrap(log.first(where: \.summary))
        XCTAssertTrue(summary.message.contains("1 mismatch"))
    }

    func testAPushThatNeverReachedTheServerLeavesEveryVerdictPending() async throws {
        try await sync(months: [thisMonth], count: 3)
        try await decide("2026-09-01", .favourite)
        try await decide("2026-09-02", .favourite)

        // The bulk update never lands: the connection drops.
        server.inject(.transportError, forPathContaining: "/api/assets", method: "PUT", exactPath: true)
        let report = await pushEngine().push(months: [thisMonth])

        XCTAssertEqual(report.outcome, .failed)
        let verdicts = try await database.writer.read { db in try Verdict.fetchAll(db) }
        XCTAssertEqual(verdicts.count, 2)
        XCTAssertTrue(
            verdicts.allSatisfy { $0.push == .pending },
            "nothing is marked pushed until the server has taken it"
        )
        let asset = try await repository.asset(id: "2026-09-01")
        XCTAssertEqual(asset?.serverFavorite, false, "and the asset still says what the server says")

        // The month is therefore not done, so nothing tidies its previews away behind the push.
        let summary = try await repository.scopeSummaries().first { $0.key == thisMonth }
        XCTAssertEqual(summary?.pendingCount, 2)
        XCTAssertFalse(summary?.isDone ?? true)
    }

    func testAVerdictTheServerDidNotStoreStaysPendingForTheNextPush() async throws {
        try await sync(months: [thisMonth], count: 3)
        try await decide("2026-09-01", .favourite)
        try await decide("2026-09-02", .favourite)

        // The bulk update is swallowed: the server answers 204 and changes nothing.
        server.inject(.status(204), forPathContaining: "/api/assets", method: "PUT", exactPath: true, times: 1)
        let report = await pushEngine().push(months: [thisMonth])

        XCTAssertEqual(report.mismatches, 2)
        for id in ["2026-09-01", "2026-09-02"] {
            let verdict = try await repository.verdict(assetId: id)
            XCTAssertEqual(verdict?.push, .pending, "\(id) is pushed again next time")
        }

        // And the next push, with the server behaving, finishes the job.
        let second = await pushEngine().push(months: [thisMonth])
        XCTAssertEqual(second.mismatches, 0)
        let settled = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertEqual(settled?.push, .pushed)
        XCTAssertEqual(server.favorite(id: "2026-09-02"), true)
    }

    // MARK: - Walkthrough: a photo deleted in the Immich app after it was culled

    func testAVerdictOnAPhotoTheServerNoLongerHasSettlesAndNeverTravels() async throws {
        try await sync(months: [thisMonth], count: 3)
        try await decide("2026-09-00", .favourite)
        try await decide("2026-09-01", .favourite)

        // Deleted in the Immich app between the cull and the push. Immich access-checks every
        // id in the bulk call, so carrying it would fail the whole push.
        server.removeAsset(id: "2026-09-00")
        server.resetRecording()

        let report = await pushEngine().push(months: [thisMonth])

        XCTAssertEqual(report.outcome, .pushed, "a 400 on the bulk call would have failed the whole push")
        XCTAssertEqual(report.favourited, 1)
        XCTAssertEqual(report.mismatches, 0, "a photo that is gone is not something the server got wrong")
        XCTAssertEqual(server.favoriteCalls.count, 1)
        XCTAssertEqual(server.favoriteCalls[0].ids, ["2026-09-01"], "only the survivor travels")

        for id in ["2026-09-00", "2026-09-01"] {
            let verdict = try await repository.verdict(assetId: id)
            XCTAssertEqual(verdict?.push, .pushed, "\(id) is settled, so it is not sent again")
        }
        let gone = try await repository.asset(id: "2026-09-00")
        XCTAssertNotNil(gone?.missingSince, "and the app writes down that the photo has gone")

        let log = try await repository.recentLog()
        XCTAssertTrue(
            log.contains { $0.message.contains("2026-09-00 is no longer on the server, nothing to push") },
            "the log says why it was written off"
        )
        XCTAssertFalse(log.contains { $0.message.contains("Push failed") })
        XCTAssertFalse(log.contains { $0.message.contains("Could not re-read 2026-09-00") })

        // Nothing is left holding the month open, and a second push has nothing to carry.
        let summary = try await repository.scopeSummaries().first { $0.key == thisMonth }
        XCTAssertEqual(summary?.pendingCount, 0)
        server.resetRecording()
        let second = await pushEngine().push(months: [thisMonth])
        XCTAssertEqual(second.outcome, .nothingToDo)
        XCTAssertTrue(server.favoriteCalls.isEmpty)
    }

    func testAPhotoTheAppAlreadyWroteOffIsNotAskedAboutAgain() async throws {
        try await sync(months: [thisMonth], count: 3)
        try await decide("2026-09-02", .favourite)
        // What the download's 404 branch leaves behind: the app knows this one has gone.
        let stamp = now
        try await database.writer.write { db in
            guard var asset = try Asset.fetchOne(db, key: "2026-09-02") else { return }
            asset.missingSince = stamp
            try asset.update(db)
        }
        server.resetRecording()

        let report = await pushEngine().push(months: [thisMonth])

        XCTAssertEqual(report.outcome, .pushed)
        XCTAssertEqual(report.favourited, 0)
        XCTAssertTrue(server.favoriteCalls.isEmpty, "nothing to send")
        XCTAssertTrue(
            server.requests(matching: "/api/assets/2026-09-02").isEmpty,
            "and nothing to ask: the app has already written it down as gone"
        )
        let verdict = try await repository.verdict(assetId: "2026-09-02")
        XCTAssertEqual(verdict?.push, .pushed)
    }

    func testAHealthyPushSaysTheReReadConfirmedIt() async throws {
        try await sync(months: [thisMonth], count: 3)
        try await decide("2026-09-01", .favourite)

        let report = await pushEngine().push(months: [thisMonth])

        XCTAssertEqual(report.mismatches, 0)
        let log = try await repository.recentLog()
        let summary = try XCTUnwrap(log.first(where: \.summary))
        XCTAssertTrue(summary.message.contains("re-read confirmed"))
        XCTAssertEqual(log.filter { $0.summary && $0.runId == report.runId }.count, 1, "one summary per run")
    }

    // MARK: - Re-check

    func testRecheckPicksUpNewPhotosAndForeignFavouriteChanges() async throws {
        try await sync(months: [thisMonth], count: 4)
        try await decide("2026-09-01", .favourite)
        let later = now.addingTimeInterval(600)

        // A photo added after the sync, and two flags flipped in the Immich app.
        server.seed([
            FakeImmichServer.FakeAsset(
                id: "2026-09-new",
                fileCreatedAt: thisMonth.startUTC.addingTimeInterval(86_400),
                updatedAt: later,
                previewByteTarget: 40_000,
                thumbnailByteTarget: 6_000
            ),
        ])
        server.serverChange(id: "2026-09-03", isFavorite: true, at: later)   // no verdict
        server.serverChange(id: "2026-09-01", isFavorite: true, at: later)   // your verdict stands
        server.resetRecording()

        let result = try await RecheckEngine(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).recheck(thisMonth, fileStore: fileStore, space: space)

        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.queued, 1, "only the new photo needs downloading")

        let newAsset = try await repository.asset(id: "2026-09-new")
        XCTAssertNotNil(newAsset)
        let newCopy = try await repository.localCopy(assetId: "2026-09-new")
        XCTAssertEqual(newCopy?.state, .queued)

        let unjudged = try await repository.asset(id: "2026-09-03")
        XCTAssertEqual(unjudged?.serverFavorite, true, "no verdict, so the server's change is taken")

        let judged = try await repository.asset(id: "2026-09-01")
        XCTAssertEqual(judged?.serverFavorite, false, "a verdict freezes the flag the push measures against")
        XCTAssertEqual(judged?.favoriteAtSync, false)

        // The filter really was a delta, not a full walk.
        let search = try XCTUnwrap(server.requests(matching: "/api/search/metadata").first?.bodyJSON)
        let filter = try XCTUnwrap(search["filter"] as? [String: Any])
        XCTAssertNotNil((filter["updatedAt"] as? [String: Any])?["gt"])
    }

    func testRecheckDoesNotMarkEverythingAsGoneFromTheServer() async throws {
        try await sync(months: [thisMonth], count: 5)
        let later = now.addingTimeInterval(600)
        server.serverChange(id: "2026-09-02", isFavorite: true, at: later)

        _ = try await RecheckEngine(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).recheck(thisMonth, fileStore: fileStore, space: space)

        let assets = try await repository.assets(in: thisMonth)
        XCTAssertEqual(assets.count, 5)
        XCTAssertTrue(assets.allSatisfy { $0.missingSince == nil }, "a delta is not evidence of absence")
    }
}
