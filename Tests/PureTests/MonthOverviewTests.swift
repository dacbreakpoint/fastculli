import XCTest
@testable import FastCulli

/// The month overview: three piles that always add up to the month.
final class MonthOverviewTests: XCTestCase {

    private func photo(
        _ id: String,
        reviewed: Bool = false,
        serverFavourite: Bool = false,
        verdict: VerdictValue? = nil
    ) -> PhotoRow {
        PhotoRow(
            id: id,
            scopeMonth: "2026-09",
            fileCreatedAt: Date(timeIntervalSince1970: 1_780_000_000),
            localDateTime: Date(timeIntervalSince1970: 1_780_000_000),
            width: 4_000,
            height: 3_000,
            serverFavorite: serverFavourite,
            favoriteAtSync: serverFavourite,
            reviewedAt: reviewed ? Date(timeIntervalSince1970: 1_780_000_100) : nil,
            missingSince: nil,
            copyState: .local,
            verdictValue: verdict,
            verdictPush: verdict == nil ? nil : .pending
        )
    }

    private var overview: MonthOverview {
        MonthOverview(photos: [
            photo("a"),
            photo("b"),
            photo("c", reviewed: true, verdict: .favourite),
            photo("d", reviewed: true, serverFavourite: true),
            photo("e", reviewed: true),
            photo("f", reviewed: true, serverFavourite: true, verdict: .notFavourite),
        ])
    }

    func testEveryPhotoIsInExactlyOnePile() {
        let overview = overview
        let counted = MonthGroup.allCases.reduce(0) { $0 + overview.count(in: $1) }
        XCTAssertEqual(counted, overview.total)

        XCTAssertEqual(overview.photos(in: .toLookAt).map(\.id), ["a", "b"])
        XCTAssertEqual(overview.photos(in: .hearted).map(\.id), ["c", "d"], "a Verdict beats the server flag")
        XCTAssertEqual(overview.photos(in: .passed).map(\.id), ["e", "f"], "f's heart was taken away")
    }

    func testProgressIsHowFarThroughTheMonthYouAreNotHowMuchYouKept() {
        let overview = overview
        XCTAssertEqual(overview.reviewed, 4)
        XCTAssertEqual(overview.total, 6)
        XCTAssertEqual(overview.percent, 67)
        XCTAssertFalse(overview.isFinished)
        XCTAssertEqual(overview.hearted, 2)
    }

    func testAMonthWithNothingInItIsFinishedRatherThanStuckAtZero() {
        let empty = MonthOverview(photos: [])
        XCTAssertEqual(empty.progress, 1)
        XCTAssertFalse(empty.isFinished, "there is nothing to have finished")
        XCTAssertEqual(empty.suggestedGroup, .passed)
    }

    func testTheOverviewOpensOnWhateverIsLeftAndFallsBackToTheHearts() {
        XCTAssertEqual(overview.suggestedGroup, .toLookAt)

        let done = MonthOverview(photos: [
            photo("c", reviewed: true, verdict: .favourite),
            photo("e", reviewed: true),
        ])
        XCTAssertEqual(done.suggestedGroup, .hearted)
        XCTAssertTrue(done.isFinished)
        XCTAssertEqual(done.percent, 100)
    }
}
