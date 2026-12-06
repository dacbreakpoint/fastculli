import XCTest
import GRDB
@testable import FastCulli

/// "Mark as done" for a month culled in the Immich web app: Immich's hearts stand, the photos
/// count as looked at, and nothing is ever sent.
final class MonthMarkerTests: EngineTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        guardAgainstUnjustifiedUnfavourites()
    }

    private var marker: MonthMarker { MonthMarker(database: database, dateSource: dateSource) }

    private func walk(_ month: MonthKey, count: Int, favouriteEvery: Int? = nil) async throws {
        seedAssets(month: month, count: count, favouriteEvery: favouriteEvery)
        try await pick([month])
        _ = try await Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).enumerate(month)
    }

    private func summary(_ month: MonthKey) async throws -> ScopeSummary {
        let summaries = try await repository.scopeSummaries()
        return try XCTUnwrap(summaries.first { $0.month == month.string })
    }

    func testAMonthCulledOnImmichBecomesDoneWithItsHeartsAndNothingIsSent() async throws {
        try await walk(thisMonth, count: 9, favouriteEvery: 3)
        server.resetRecording()

        let result = try await marker.markDone(thisMonth)

        XCTAssertEqual(result.marked, 9)
        let month = try await summary(thisMonth)
        XCTAssertTrue(month.isDone, "every photo looked at, nothing pending")
        XCTAssertTrue(month.isGone, "and nothing had to be downloaded for it")
        XCTAssertEqual(month.favouriteCount, 3, "Immich's own hearts stand")
        XCTAssertNotNil(month.markedDoneAt)

        let verdicts = try await database.writer.read { db in try Verdict.fetchCount(db) }
        XCTAssertEqual(verdicts, 0, "no Verdict, so a push has nothing to send")
        let push = await PushEngine(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).push(months: [thisMonth])
        XCTAssertEqual(push.favourited + push.unfavourited, 0)
        XCTAssertTrue(server.favoriteCalls.isEmpty, "nothing on the server changed")
        XCTAssertEqual(
            MonthPanelState(summary: month, count: nil, estimateBytes: { _ in 0 }),
            .gone(hearts: 3, culledAt: now, photos: 9)
        )
    }

    func testQueuedPreviewsOfAMarkedMonthNoLongerComeDown() async throws {
        try await walk(thisMonth, count: 4)
        let download = DownloadEngine(
            client: client(), database: database, repository: repository, fileStore: fileStore,
            space: space, dateSource: dateSource, backoff: { _ in }
        )
        _ = try await download.enqueue(months: [thisMonth])

        let result = try await marker.markDone(thisMonth)

        XCTAssertEqual(result.dequeued, 4)
        let ready = try await download.readyCount(months: [thisMonth])
        XCTAssertEqual(ready, 0, "an automatic resume finds nothing to fetch")
        let summary = try await repository.scopeSummaries().first { $0.key == thisMonth }
        XCTAssertEqual(summary?.isDownloading, false)
    }

    func testReopeningTakesBackOnlyTheMarksItWrote() async throws {
        try await walk(thisMonth, count: 5)
        let earlier = now.addingTimeInterval(-3600)
        try await database.writer.write { db in
            // Looked at in the viewer before: one passed, one hearted.
            try db.execute(sql: "UPDATE asset SET reviewedAt = ? WHERE id IN ('2026-09-00', '2026-09-01')", arguments: [earlier])
            try Verdict(assetId: "2026-09-01", value: .favourite, decidedAt: earlier, push: .pushed).save(db)
        }

        let marked = try await marker.markDone(thisMonth)
        XCTAssertEqual(marked.marked, 3, "only what nobody had looked at")

        let reopened = try await marker.reopen(thisMonth)

        XCTAssertEqual(reopened.marked, 3)
        let month = try await summary(thisMonth)
        XCTAssertEqual(month.reviewedCount, 2, "the viewer's marks stay")
        XCTAssertNil(month.markedDoneAt)
        XCTAssertFalse(month.isDone)
        let verdict = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertEqual(verdict?.value, .favourite)
    }

    func testANewPhotoAfterwardsOpensTheMonthAgainOnItsOwn() async throws {
        try await walk(thisMonth, count: 3)
        try await marker.markDone(thisMonth)

        seedAssets(month: thisMonth, count: 4)
        _ = try await Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).enumerate(thisMonth)

        let month = try await summary(thisMonth)
        XCTAssertFalse(month.isDone, "the new photo is still to look at")
        XCTAssertEqual(month.reviewedCount, 3)
    }
}
