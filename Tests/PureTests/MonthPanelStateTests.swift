import XCTest
@testable import FastCulli

/// The panel's one verb per month, as a table: every state the panel can be in, read
/// off a database row rather than off what an engine thinks it is doing.
final class MonthPanelStateTests: XCTestCase {

    private let august = MonthKey(year: 2026, month: 8)

    /// A plain estimate so the sentences are readable: 250 KB a photo.
    private func estimate(_ count: Int) -> Int { count * 250_000 }

    private func summary(
        _ month: MonthKey,
        serverCount: Int? = nil,
        assetCount: Int,
        reviewable: Int? = nil,
        local: Int,
        unreviewedLocal: Int? = nil,
        queued: Int = 0,
        failed: Int = 0,
        reviewed: Int = 0,
        favourites: Int = 0,
        pending: Int = 0,
        bytes: Int = 0,
        lastReviewedAt: Date? = nil
    ) -> ScopeSummary {
        ScopeSummary(
            month: month.string,
            serverCount: serverCount,
            cursorIndex: 0,
            lastSyncAt: nil,
            assetCount: assetCount,
            reviewableCount: reviewable ?? assetCount,
            localCount: local,
            unreviewedLocalCount: unreviewedLocal ?? max(0, local - reviewed),
            queuedCount: queued,
            failedCount: failed,
            reviewedCount: reviewed,
            favouriteCount: favourites,
            pendingCount: pending,
            conflictCount: 0,
            missingCount: assetCount - (reviewable ?? assetCount),
            bytes: bytes,
            lastReviewedAt: lastReviewedAt
        )
    }

    private func state(
        _ summary: ScopeSummary?,
        count: MonthCount? = nil,
        downloading: Bool = false,
        wait: ResumePolicy.Wait? = nil,
        patchy: Bool = false,
        asked: Bool = false,
        usableBytes: Int64? = nil
    ) -> MonthPanelState {
        MonthPanelState(
            summary: summary,
            count: count,
            downloading: downloading,
            wait: wait,
            patchy: patchy,
            asked: asked,
            usableBytes: usableBytes,
            estimateBytes: estimate
        )
    }

    // MARK: - The table

    func testAMonthNobodyHasCountedHasNoHonestSentence() {
        XCTAssertEqual(state(nil), .counting)
        XCTAssertEqual(
            state(summary(august, assetCount: 0, local: 0)),
            .counting,
            "a Scope with no count and no assets is still counting"
        )
        XCTAssertEqual(state(nil).primary, .none)
        XCTAssertFalse(state(nil).primaryEnabled)
    }

    func testAMonthNobodyCanCountNowSaysWhatItWaitsForInsteadOfADeadButton() {
        let away = state(nil, wait: .server)
        XCTAssertEqual(away, .uncounted(wait: .server))
        XCTAssertEqual(away.primary, .none)
        XCTAssertEqual(away.primaryLook, .sentence)
        XCTAssertEqual(away.primaryTitle, "Counts on its own when your server answers")
        XCTAssertEqual(state(summary(august, assetCount: 0, local: 0), wait: .network), .uncounted(wait: .network))
        XCTAssertEqual(state(nil, wait: .wifi), .counting, "counting is a few bytes and goes on cellular")
    }

    func testAMonthThatWasNeverPickedReadsItsCountFromTheCache() {
        let state = state(nil, count: MonthCount(month: august, serverCount: 288, countedAt: .distantPast))

        XCTAssertEqual(state, .notLocal(serverCount: 288, estimateBytes: estimate(288)))
        XCTAssertEqual(state.primaryTitle, "Download 288 photos")
        XCTAssertEqual(state.primary, .download)
        XCTAssertFalse(state.gridEnabled)
        XCTAssertNil(state.track)
    }

    func testADownloadingMonthCanBeCulledAsItArrives() {
        let state = state(summary(august, assetCount: 288, local: 88, queued: 200, favourites: 19), downloading: true)

        XCTAssertEqual(state, .downloading(local: 88, total: 288, hearts: 19))
        XCTAssertEqual(state.primaryTitle, "Cull the 88 here")
        XCTAssertEqual(state.primary, .cullArrived)
        XCTAssertFalse(state.primaryIsJob, "culling is not a job, so a running download does not grey it out")
        XCTAssertTrue(state.showsPause)
        XCTAssertEqual(state.sentence, "88 of 288 here · continues in background")
        XCTAssertEqual(state.arrival?.fraction ?? 0, 88.0 / 288.0, accuracy: 0.0001)
        XCTAssertEqual(state.arrival?.waiting, false)
        XCTAssertEqual(state.titleHearts?.count, 19)
        XCTAssertEqual(state.titleHearts?.detail, "on Immich")
    }

    func testADownloadThatHasNotLandedAnythingYetHasNothingToCull() {
        let state = state(summary(august, assetCount: 288, local: 0, queued: 288), downloading: true)

        XCTAssertEqual(state.primaryTitle, "Downloading…")
        XCTAssertFalse(state.primaryEnabled)
    }

    func testAPatchyNetworkKeepsGoingAndSaysSo() {
        let state = state(summary(august, assetCount: 288, local: 88, queued: 200), downloading: true, patchy: true)

        XCTAssertEqual(state.sentence, "88 of 288 here · patchy network, keeps going")
        XCTAssertEqual(state.tertiary(wifiOnly: true), "If the signal drops it picks up where it stopped.")
    }

    func testQueuedPreviewsTheNetworkHoldsBackWaitInsteadOfOfferingADownload() {
        let state = state(summary(august, assetCount: 288, local: 88, queued: 200), wait: .network)

        XCTAssertEqual(state, .waiting(local: 88, total: 288, hearts: 0, reason: .network))
        XCTAssertEqual(state.sentence, "88 of 288 here · waiting for network")
        XCTAssertEqual(state.primaryTitle, "Cull the 88 here")
        XCTAssertEqual(state.tertiary(wifiOnly: true), "Resumes on its own. The 88 here are ready to cull.")
        XCTAssertEqual(state.arrival?.waiting, true)
        XCTAssertTrue(state.gridEnabled)
        XCTAssertEqual(
            self.state(summary(august, assetCount: 288, local: 88, queued: 200), wait: .server).tail,
            "Waiting for your server"
        )
        XCTAssertEqual(
            self.state(summary(august, assetCount: 288, local: 88, queued: 200), wait: .wifi).tail,
            "Waiting for Wi-Fi"
        )
    }

    func testAMonthNotHereOfflineIsQueuedNotRefused() {
        let count = MonthCount(month: august, serverCount: 640, countedAt: .distantPast)
        let state = state(nil, count: count, wait: .network)

        XCTAssertEqual(state.primaryTitle, "Download 640 photos when online")
        XCTAssertEqual(state.primary, .queue)
        XCTAssertTrue(state.primaryEnabled, "no dead button")
        XCTAssertTrue(state.tertiary(wifiOnly: true)?.contains("starts on its own when the network is back") ?? false)

        let onCellular = self.state(nil, count: count, wait: .wifi)
        XCTAssertEqual(onCellular.primaryTitle, "Download 640 photos", "on cellular the verb works; the previews wait for Wi-Fi")
        XCTAssertEqual(onCellular.primary, .queue)
        XCTAssertEqual(onCellular.tertiary(wifiOnly: true), "Starts on Wi-Fi on its own.")
    }

    func testAMonthAskedForOfflineWaitsWithNothingHereYet() {
        let count = MonthCount(month: august, serverCount: 640, countedAt: .distantPast)
        let state = state(summary(august, assetCount: 0, local: 0), count: count, wait: .network, asked: true)

        XCTAssertEqual(state, .waiting(local: 0, total: 640, hearts: 0, reason: .network))
        XCTAssertEqual(state.primaryLook, .sentence, "nothing to cull yet and nothing to tap: the sentence says it")
        XCTAssertEqual(state.primary, .none)
        XCTAssertEqual(state.primaryTitle, "Starts on its own when the network is back")
        XCTAssertNil(state.tertiary(wifiOnly: true), "the sentence in place of the button says it once")
    }

    func testAMonthWithChangesThatCannotGoSaysSoInsteadOfAFailingButton() {
        let state = state(
            summary(august, assetCount: 340, local: 340, reviewed: 340, favourites: 63, pending: 12, bytes: 143_000_000),
            wait: .network
        )

        XCTAssertEqual(state.primaryLook, .sentence)
        XCTAssertEqual(state.primary, .none)
        XCTAssertEqual(state.primaryTitle, "12 changes wait for the network")
        XCTAssertEqual(
            state.tertiary(wifiOnly: true, autoRemove: true),
            "They push on their own, then the \(ByteText.short(143_000_000)) of previews are removed. Nothing to do here."
        )
        XCTAssertEqual(
            state.tertiary(wifiOnly: true, autoRemove: false),
            "They push on their own when the network is back. Nothing to do here."
        )

        let onCellular = self.state(
            summary(august, assetCount: 340, local: 340, reviewed: 340, favourites: 63, pending: 12, bytes: 143_000_000),
            wait: .wifi
        )
        XCTAssertEqual(onCellular.primary, .pushThenDiscard, "a push is kilobytes: Wi-Fi only holds nothing back")
    }

    func testAGoneMonthOfflineOffersToComeBackWhenOnline() {
        let state = state(
            summary(august, serverCount: 410, assetCount: 410, local: 0, reviewed: 410, favourites: 58),
            wait: .server
        )

        XCTAssertEqual(state.primaryTitle, "Download again when online")
        XCTAssertEqual(state.primary, .queue)
        XCTAssertEqual(state.titleHearts?.detail, "hearts")
    }

    func testAHalfArrivedMonthThatIsNotRunningOffersTheRest() {
        let state = state(summary(august, assetCount: 288, local: 100, queued: 188))

        XCTAssertEqual(state, .paused(local: 100, total: 288))
        XCTAssertEqual(state.primaryTitle, "Download 188 more")
        XCTAssertTrue(state.gridEnabled)
        XCTAssertEqual(state.arrival?.fraction ?? 0, 100.0 / 288.0, accuracy: 0.0001)
        XCTAssertEqual(state.arrival?.waiting, true)
    }

    func testAHalfDownloadedMonthWithParkedFailuresDoesNotReadAsFreshOrComplete() {
        let state = state(
            summary(august, assetCount: 500, local: 180, unreviewedLocal: 180, queued: 0, failed: 320, reviewed: 0)
        )

        XCTAssertEqual(state, .paused(local: 180, total: 500, cause: .failed(320)))
        XCTAssertEqual(state.primaryTitle, "Download 320 more")
        XCTAssertEqual(state.primary, .download)
        XCTAssertTrue(state.sentence.contains("180 of 500"))
        XCTAssertTrue(state.sentence.contains("320 previews failed"))
        XCTAssertEqual(state.arrival?.fraction ?? 0, 180.0 / 500.0, accuracy: 0.0001)
    }

    func testAHalfDownloadedMonthWithoutEnoughSpaceReportsStoragePause() {
        // 320 remaining photos at 250 KB each need 80 MB; only 10 MB usable above reserve.
        let state = state(
            summary(august, assetCount: 500, local: 180, unreviewedLocal: 180, queued: 320),
            usableBytes: 10_000_000
        )

        XCTAssertEqual(state, .paused(local: 180, total: 500, cause: .storage(shortfallBytes: 70_000_000)))
        XCTAssertEqual(state.primaryTitle, "Download 320 more")
        XCTAssertTrue(state.sentence.contains("paused for storage"))
        XCTAssertTrue(state.tail?.contains("Paused for storage") == true)
        XCTAssertTrue(state.tertiary(wifiOnly: true)?.contains("Storage") == true)
    }

    func testAHalfDownloadedMonthWithMissingUnreviewedCopiesReadsAsPaused() {
        let state = state(
            summary(august, assetCount: 500, local: 180, unreviewedLocal: 180, queued: 0, failed: 0, reviewed: 0)
        )

        XCTAssertEqual(state, .paused(local: 180, total: 500, cause: .incomplete))
        XCTAssertEqual(state.primaryTitle, "Download 320 more")
    }

    func testAHalfArrivedMonthCountsOnlyThePhotosTheServerStillHas() {
        // Four photos were walked, one has since left the server: two are here, one is queued
        // and the fourth can never come.
        let state = state(summary(august, assetCount: 4, reviewable: 3, local: 2, queued: 1))

        XCTAssertEqual(state, .paused(local: 2, total: 3))
        XCTAssertEqual(
            state.primaryTitle, "Download 1 more",
            "a photo the server no longer has is not one more download"
        )
        XCTAssertTrue(state.sentence.contains("2 of 3 on this phone"))
    }

    func testAMonthOnThisPhoneWithNothingLookedAtAsksToStart() {
        let state = state(summary(august, assetCount: 340, local: 340, bytes: 95_000_000))

        XCTAssertEqual(state, .fresh(local: 340, hearts: 0, bytes: 95_000_000))
        XCTAssertEqual(state.primaryTitle, "Start culling")
        XCTAssertTrue(state.sentence.contains("nothing looked at yet"))
        XCTAssertNil(state.track, "a fresh month without hearts draws no track at all")
        XCTAssertEqual(state.stats.map(\.symbol), ["photo", "arrow.down.circle"])
        XCTAssertEqual(state.tail, "Nothing looked at yet")
        XCTAssertNil(state.titleHearts, "no hearts, no heart count on the title row")
    }

    func testAFreshMonthShowsTheHeartsImmichAlreadyHolds() {
        let state = state(summary(august, assetCount: 340, local: 340, favourites: 41, bytes: 95_000_000))

        XCTAssertEqual(state, .fresh(local: 340, hearts: 41, bytes: 95_000_000))
        XCTAssertTrue(state.sentence.contains("41 hearts on Immich"))
        XCTAssertEqual(state.titleHearts?.count, 41)
        XCTAssertEqual(state.titleHearts?.detail, "on Immich", "nothing culled here: the hearts are Immich's own")
        XCTAssertEqual(state.track?.hearted ?? 0, 41.0 / 340.0, accuracy: 0.0001, "hearts draw before anything is looked at")
        XCTAssertEqual(state.track?.seen ?? -1, 0, accuracy: 0.0001)
    }

    func testAMonthHalfwayThroughCountsWhatIsLeft() {
        let state = state(
            summary(august, assetCount: 340, local: 340, reviewed: 120, favourites: 41, bytes: 95_000_000)
        )

        XCTAssertEqual(state, .inProgress(reviewed: 120, local: 340, hearts: 41, bytes: 95_000_000))
        XCTAssertEqual(state.primaryTitle, "Continue · 220 left")
        guard let track = state.track else { return XCTFail("a month in progress draws a track") }
        XCTAssertEqual(track.hearted, 41.0 / 340.0, accuracy: 0.0001)
        XCTAssertEqual(track.seen, (120.0 - 41.0) / 340.0, accuracy: 0.0001)
    }

    func testHeartsTheServerAlreadyHeldDrawAsHearts() {
        let state = state(
            summary(august, assetCount: 12, local: 12, reviewed: 1, favourites: 3, bytes: 3_300_000)
        )

        guard let track = state.track else { return XCTFail("a month in progress draws a track") }
        XCTAssertEqual(track.hearted, 3.0 / 12.0, accuracy: 0.0001, "a heart is a heart wherever it came from")
        XCTAssertEqual(track.seen, 0, accuracy: 0.0001, "looked at never overlaps the hearts")
        XCTAssertEqual(state.stats.map(\.symbol), ["photo", "eye", "arrow.down.circle"])
        XCTAssertEqual(state.stats[1].label, "1 of 12 looked at")
        XCTAssertEqual(state.titleHearts?.detail, "hearts")
        XCTAssertNil(state.tail, "the glyph row says it all")
    }

    func testANewPhotoInATidiedMonthIsTheWholeJobRatherThanAFullyLookedAtMonth() {
        // September was culled to the end, pushed and tidied away; one photo has arrived since
        // and came down on its own. Four reviewed marks, one preview: the preview is the job.
        let state = state(
            summary(
                august, assetCount: 5, local: 1, unreviewedLocal: 1, reviewed: 4,
                favourites: 2, bytes: 40_000
            )
        )

        XCTAssertEqual(state, .inProgress(reviewed: 0, local: 1, hearts: 2, bytes: 40_000))
        XCTAssertEqual(state.primaryTitle, "Continue · 1 left")
        XCTAssertEqual(state.primary, .continueCulling, "and the primary never offers to discard it unlooked at")
    }

    func testAMonthCulledToTheEndOfWhatIsHereStillAsksForTheRest() {
        // The same month one step earlier: the new photo is known but not downloaded yet, so
        // everything on the phone has been looked at and the month has not.
        let state = state(
            summary(august, assetCount: 5, local: 4, unreviewedLocal: 0, reviewed: 4, favourites: 2, bytes: 160_000)
        )

        XCTAssertEqual(state, .paused(local: 4, total: 5))
        XCTAssertEqual(state.primaryTitle, "Download 1 more")
        XCTAssertNotEqual(state.primary, .discard, "not fully looked at, so nothing offers to discard it")
    }

    func testAFullyLookedAtMonthWithVerdictsStillToPushOffersThePush() {
        let state = state(
            summary(august, assetCount: 340, local: 340, reviewed: 340, favourites: 63, pending: 12, bytes: 143_000_000)
        )

        XCTAssertEqual(state, .donePending(hearts: 63, pending: 12, bytes: 143_000_000, photos: 340))
        XCTAssertEqual(state.primaryTitle, "Push 12 changes, then remove previews")
        XCTAssertEqual(state.primary, .pushThenDiscard)
        XCTAssertTrue(state.sentence.contains("12 changes not on Immich yet"))
        guard let track = state.track else { return XCTFail("a fully looked at month draws a full track") }
        XCTAssertEqual(track.hearted, 63.0 / 340.0, accuracy: 0.0001)
        XCTAssertEqual(track.hearted + track.seen, 1, accuracy: 0.0001)
    }

    func testAFullyPushedMonthStillHoldingPreviewsOffersTheDiscard() {
        let state = state(
            summary(august, assetCount: 340, local: 340, reviewed: 340, favourites: 63, bytes: 143_000_000)
        )

        XCTAssertEqual(state, .doneLocal(hearts: 63, bytes: 143_000_000, photos: 340))
        XCTAssertEqual(state.primary, .discard)
        XCTAssertTrue(state.primaryTitle.hasPrefix("Remove previews · "))
        XCTAssertEqual(state.tertiary(wifiOnly: true), "Your hearts and the log stay · download again any time")
        XCTAssertTrue(state.gridEnabled)
    }

    func testADoneAndDiscardedMonthIsGoneAndAsksForNothing() {
        let culledAt = Date(timeIntervalSince1970: 1_752_500_000)
        let state = state(
            summary(august, serverCount: 410, assetCount: 410, local: 0, reviewed: 410, favourites: 58, lastReviewedAt: culledAt)
        )

        XCTAssertEqual(state, .gone(hearts: 58, culledAt: culledAt, photos: 410))
        XCTAssertEqual(state.primaryTitle, "Download again")
        XCTAssertEqual(state.primaryLook, .quiet, "a month that asks for nothing is drawn quiet")
        XCTAssertFalse(state.asksForSomething)
        XCTAssertFalse(state.gridEnabled)
        XCTAssertTrue(state.sentence.contains("not on this phone"))
    }

    func testAMonthDiscardedHalfwayThroughAsksToBeDownloadedAgainRatherThanReadingAsCulled() {
        let state = state(
            summary(august, serverCount: 300, assetCount: 300, local: 0, reviewed: 10, favourites: 4)
        )

        XCTAssertEqual(
            state, .notLocal(serverCount: 300, estimateBytes: estimate(300), hearts: 4),
            "gone means done; ten of three hundred is not, and the four hearts it has are still said"
        )
        XCTAssertEqual(state.primaryTitle, "Download 300 photos")
        XCTAssertNil(state.track, "and there is no full track to claim it was finished")
        XCTAssertTrue(state.asksForSomething)
    }

    /// The user's report: Immich opened on December although December had no photos at all.
    func testAMonthTheServerHasNoPhotosForAsksForNothing() {
        let empty = state(nil, count: MonthCount(month: august, serverCount: 0, favouriteCount: 0, countedAt: .distantPast))
        XCTAssertFalse(empty.asksForSomething, "a download of nothing is not something to do")
    }

    func testAMonthWaitingOnAPushIsNotGoneEither() {
        let state = state(
            summary(august, serverCount: 300, assetCount: 300, local: 0, reviewed: 300, favourites: 4, pending: 2)
        )

        XCTAssertEqual(state, .notLocal(serverCount: 300, estimateBytes: estimate(300), hearts: 4))
    }

    func testAMonthWhosePhotoLeftTheServerCanStillBeDone() {
        let state = state(
            summary(august, assetCount: 4, reviewable: 3, local: 3, reviewed: 3, favourites: 1, bytes: 1_000_000)
        )

        XCTAssertEqual(state, .doneLocal(hearts: 1, bytes: 1_000_000, photos: 4))
        XCTAssertEqual(state.primary, .discard)
    }

    // MARK: - Picking

    func testThePickSaysWhatItCostsAndWhatIsLeftAfterwards() {
        let assessment = StorageAssessment(
            estimateBytes: 320_000_000, freeBytes: 44_000_000_000, reserveBytes: 6_000_000_000
        )
        let state = MonthPanelState.picking(
            months: [MonthKey(year: 2026, month: 7), august, MonthKey(year: 2026, month: 9)],
            photos: 1_140,
            bytes: 320_000_000,
            assessment: assessment
        )

        XCTAssertEqual(state.title, "3 months")
        XCTAssertEqual(state.subtitle, "Jul, Aug, Sep")
        XCTAssertEqual(state.primaryTitle, "Download 3 months")
        XCTAssertTrue(state.showsClear)
        XCTAssertTrue(state.primaryEnabled)
        XCTAssertTrue(state.sentence.contains("1,140 photos") || state.sentence.contains("1140 photos"))
        XCTAssertTrue(state.sentence.contains("leaves"), "got \(state.sentence)")
        XCTAssertFalse(
            state.sentence.contains(ByteText.short(assessment.usableBytes - 320_000_000)),
            "\"free\" means the same thing here as on the storage line, not free above the reserve"
        )
        XCTAssertTrue(
            state.sentence.contains(ByteText.short(assessment.freeBytes - 320_000_000)),
            "got \(state.sentence)"
        )
    }

    func testAPickThatDoesNotFitSaysHowMuchIsMissingAndCannotBeStarted() {
        let assessment = StorageAssessment(
            estimateBytes: 8_000_000_000, freeBytes: 8_000_000_000, reserveBytes: 6_000_000_000
        )
        let state = MonthPanelState.picking(
            months: [august], photos: 30_000, bytes: 8_000_000_000, assessment: assessment
        )

        XCTAssertFalse(state.primaryEnabled)
        XCTAssertTrue(state.sentence.contains("more than there is room for"), "got \(state.sentence)")
        XCTAssertEqual(state.title, "1 month")
    }
}
