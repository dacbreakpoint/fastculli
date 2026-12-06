import GRDB
import XCTest
@testable import FastCulli

/// The VerdictBook against a real database: what a decision writes is what a push sends, so the
/// safety rules are checked on the rows, and twice on the wire through the fake.
final class VerdictBookTests: EngineTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        guardAgainstUnjustifiedUnfavourites()
    }

    /// Four photos in this month, walked but not downloaded; `-00` is a favourite on the server.
    private func walk() async throws {
        seedAssets(month: thisMonth, count: 4, favouriteEvery: 4)
        try await pick([thisMonth])
        _ = try await Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).enumerate(thisMonth)
    }

    /// A book whose clock says what the test says.
    private func book(at date: Date) -> VerdictBook {
        VerdictBook(database: database, dateSource: .fixed(date))
    }

    private func push() async -> PushEngine.Report {
        await PushEngine(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).push(months: [thisMonth], confirmedUnfavourites: true)
    }

    private func verdicts() async throws -> [String: Verdict] {
        try await database.writer.read { db in
            try Verdict.fetchAll(db).reduce(into: [:]) { $0[$1.assetId] = $1 }
        }
    }

    // MARK: - Recording

    func testADecisionIsAPendingVerdictAndAReviewedMarkInOne() async throws {
        try await walk()

        let entry = try await verdictBook.record(.favourite, for: "2026-09-01")

        let verdict = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertEqual(verdict?.value, .favourite)
        XCTAssertEqual(verdict?.push, .pending)
        XCTAssertEqual(verdict?.decidedAt, now)
        let asset = try await repository.asset(id: "2026-09-01")
        XCTAssertEqual(asset?.reviewedAt, now)
        XCTAssertNil(entry.before)
        XCTAssertNil(entry.reviewedBefore)
    }

    func testAPassMarksReviewedAndWritesNoVerdict() async throws {
        try await walk()

        try await verdictBook.record(.pass, for: "2026-09-02")

        let all = try await verdicts()
        XCTAssertTrue(all.isEmpty)
        let asset = try await repository.asset(id: "2026-09-02")
        XCTAssertEqual(asset?.reviewedAt, now)
    }

    func testAPushedVerdictChangedAgainIsPendingAgain() async throws {
        try await walk()
        try await verdictBook.record(.favourite, for: "2026-09-01")
        _ = await push()
        let pushed = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertEqual(pushed?.push, .pushed)

        let later = now.addingTimeInterval(60)
        try await book(at: later).record(.notFavourite, for: "2026-09-01")

        let changed = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertEqual(changed?.value, .notFavourite)
        XCTAssertEqual(changed?.push, .pending, "a new decision travels again")
        XCTAssertEqual(changed?.decidedAt, later)
    }

    // MARK: - Undo

    func testUndoOfAFirstDecisionLeavesNoVerdictAndNoReviewedMark() async throws {
        try await walk()
        let entry = try await verdictBook.record(.favourite, for: "2026-09-01")

        let carried = try await verdictBook.undo(entry)

        XCTAssertNil(carried)
        let all = try await verdicts()
        XCTAssertTrue(all.isEmpty)
        let asset = try await repository.asset(id: "2026-09-01")
        XCTAssertNil(asset?.reviewedAt, "the photo is as unlooked-at as it was")
        let report = await push()
        XCTAssertEqual(report.outcome, .nothingToDo)
        XCTAssertTrue(server.favoriteCalls.isEmpty)
    }

    func testUndoRestoresTheExactVerdictItReplaced() async throws {
        try await walk()
        // Decided and pushed yesterday: an un-favourite of the server's own heart.
        let yesterday = now.addingTimeInterval(-86_400)
        try await book(at: yesterday).record(.notFavourite, for: "2026-09-00")
        _ = await push()
        let before = try await repository.verdict(assetId: "2026-09-00")
        XCTAssertEqual(before?.push, .pushed)
        server.resetRecording()

        let entry = try await verdictBook.record(.favourite, for: "2026-09-00")
        try await verdictBook.undo(entry)

        let after = try await repository.verdict(assetId: "2026-09-00")
        XCTAssertEqual(after, before, "value, time and push state, exactly")
        let asset = try await repository.asset(id: "2026-09-00")
        XCTAssertEqual(asset?.reviewedAt, yesterday, "the reviewed mark is the one it had")
        let report = await push()
        XCTAssertEqual(report.outcome, .nothingToDo, "nothing to send: Immich already has it")
    }

    func testUndoOfAPendingDecisionOverAPendingOneBringsThatOneBack() async throws {
        try await walk()
        try await verdictBook.record(.notFavourite, for: "2026-09-00")
        let before = try await repository.verdict(assetId: "2026-09-00")

        let entry = try await book(at: now.addingTimeInterval(5)).record(.favourite, for: "2026-09-00")
        try await verdictBook.undo(entry)

        let after = try await repository.verdict(assetId: "2026-09-00")
        XCTAssertEqual(after, before)
        XCTAssertEqual(after?.push, .pending, "still on its way to Immich")
    }

    /// The decision reached Immich before it was undone: what it replaced has to travel again,
    /// because Immich no longer holds it.
    func testUndoAfterThePushSendsTheOldDecisionAgain() async throws {
        try await walk()
        let yesterday = now.addingTimeInterval(-86_400)
        try await book(at: yesterday).record(.notFavourite, for: "2026-09-00")
        _ = await push()
        let entry = try await verdictBook.record(.favourite, for: "2026-09-00")
        _ = await push()
        XCTAssertEqual(server.favorite(id: "2026-09-00"), true)

        let later = now.addingTimeInterval(30)
        try await book(at: later).undo(entry)

        let restored = try await repository.verdict(assetId: "2026-09-00")
        XCTAssertEqual(restored?.value, .notFavourite)
        XCTAssertEqual(restored?.push, .pending)
        XCTAssertEqual(restored?.decidedAt, later)
        _ = await push()
        XCTAssertEqual(server.favorite(id: "2026-09-00"), false)
    }

    func testUndoLeavesANewerDecisionAlone() async throws {
        try await walk()
        let first = try await verdictBook.record(.favourite, for: "2026-09-01")
        try await book(at: now.addingTimeInterval(5)).record(.notFavourite, for: "2026-09-01")

        try await verdictBook.undo(first)

        let verdict = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertEqual(verdict?.value, .notFavourite, "the newer decision stands")
        let asset = try await repository.asset(id: "2026-09-01")
        XCTAssertNotNil(asset?.reviewedAt)
    }

    // MARK: - Clearing

    /// Taking back a heart Immich already holds removes the Verdict and nothing more: the heart
    /// stays on the server until somebody decides "not a favourite" in so many words.
    func testClearingAHeartImmichHasNeverSendsAnUnFavourite() async throws {
        try await walk()
        try await verdictBook.record(.favourite, for: "2026-09-01")
        _ = await push()
        server.resetRecording()

        try await verdictBook.clear("2026-09-01")

        let cleared = try await repository.verdict(assetId: "2026-09-01")
        XCTAssertNil(cleared)
        var report = await push()
        XCTAssertEqual(report.outcome, .nothingToDo)
        XCTAssertTrue(server.favoriteCalls.isEmpty)
        XCTAssertEqual(server.favorite(id: "2026-09-01"), true)

        try await verdictBook.record(.notFavourite, for: "2026-09-01")
        report = await push()
        XCTAssertEqual(report.unfavourited, 1)
        XCTAssertEqual(server.favoriteCalls.map(\.ids), [["2026-09-01"]])
        XCTAssertEqual(server.favorite(id: "2026-09-01"), false)
    }

    // MARK: - Nobody's decision

    func testNothingWritesAVerdictForAPhotoNobodyJudged() async throws {
        try await walk()

        try await verdictBook.record(.pass, for: "2026-09-00")
        try await verdictBook.record(.pass, for: "2026-09-02")
        try await verdictBook.clear("2026-09-03")
        let undone = try await verdictBook.record(.favourite, for: "2026-09-03")
        try await verdictBook.undo(undone)
        let unknown = try await verdictBook.record(.notFavourite, for: "not-an-asset")
        try await verdictBook.undo(unknown)
        try await verdictBook.toggleFavourite("2026-09-01")

        let all = try await verdicts()
        XCTAssertEqual(Set(all.keys), ["2026-09-01"], "only the photo somebody hearted")
        XCTAssertNil(unknown.written)
        let report = await push()
        XCTAssertEqual(report.unfavourited, 0)
        XCTAssertEqual(server.favoriteCalls.map(\.isFavorite), [true])
    }
}
