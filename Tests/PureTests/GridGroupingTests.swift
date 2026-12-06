import XCTest
@testable import FastCulli

final class GridGroupingTests: XCTestCase {

    private func photo(
        _ id: String,
        _ iso: String,
        localOffsetHours: Int = 0,
        serverFavourite: Bool = false,
        verdict: VerdictValue? = nil,
        push: PushState? = nil,
        reviewed: Bool = false,
        copy: CopyState = .local
    ) -> PhotoRow {
        let taken = ImmichDateFormat.read(iso)!
        return PhotoRow(
            id: id,
            scopeMonth: MonthKey(utcOf: taken).string,
            fileCreatedAt: taken,
            localDateTime: taken.addingTimeInterval(Double(localOffsetHours) * 3_600),
            width: 4_032,
            height: 3_024,
            serverFavorite: serverFavourite,
            favoriteAtSync: nil,
            reviewedAt: reviewed ? taken : nil,
            missingSince: nil,
            copyState: copy,
            verdictValue: verdict,
            verdictPush: verdict == nil ? nil : (push ?? .pending)
        )
    }

    private var library: [PhotoRow] {
        [
            photo("aug-1", "2026-08-14T09:00:00.000Z", reviewed: true),
            photo("aug-2", "2026-08-14T18:00:00.000Z", serverFavourite: true, reviewed: true),
            photo("aug-3", "2026-08-30T11:00:00.000Z"),
            photo("sep-1", "2026-09-02T07:30:00.000Z", reviewed: true),
            photo("sep-2", "2026-09-02T08:30:00.000Z", verdict: .favourite, reviewed: true),
            photo("sep-3", "2026-09-19T20:00:00.000Z"),
        ]
    }

    func testMonthsAreNewestFirstAndPhotosInsideAMonthAreChronological() {
        let sections = GridGrouping.sections(from: library, filter: .all)

        XCTAssertEqual(sections.map(\.month.string), ["2026-09", "2026-08"])
        XCTAssertEqual(sections[0].photos.map(\.id), ["sep-1", "sep-2", "sep-3"])
        XCTAssertEqual(sections[1].photos.map(\.id), ["aug-1", "aug-2", "aug-3"])
    }

    func testDaysAreSubHeadersInsideAMonth() {
        let sections = GridGrouping.sections(from: library, filter: .all)

        XCTAssertEqual(sections[0].days.count, 2, "2 and 19 September")
        XCTAssertEqual(sections[0].days[0].photos.map(\.id), ["sep-1", "sep-2"])
        XCTAssertEqual(sections[0].days[1].photos.map(\.id), ["sep-3"])
        XCTAssertLessThan(sections[0].days[0].day, sections[0].days[1].day)
    }

    func testTheDaySubHeaderFollowsTheWallClockNotTheUTCInstant() {
        // Shot at 23:30 UTC on the 2nd, which is 01:30 local on the 3rd.
        let lateNight = photo("late", "2026-09-02T23:30:00.000Z", localOffsetHours: 2)
        let sections = GridGrouping.sections(from: [lateNight], filter: .all)

        let day = try! XCTUnwrap(sections.first?.days.first?.day)
        XCTAssertEqual(Calendar.utc.component(.day, from: day), 3)
        XCTAssertEqual(sections[0].month.string, "2026-09", "the Scope is still the UTC month")
    }

    func testUnreviewedFilterKeepsOnlyWhatIsStillToDo() {
        let sections = GridGrouping.sections(from: library, filter: .unreviewed)

        XCTAssertEqual(GridGrouping.order(from: sections).map(\.id), ["sep-3", "aug-3"])
    }

    func testFavouritesFilterCountsAVerdictAsWellAsAServerFlag() {
        let sections = GridGrouping.sections(from: library, filter: .favourites)

        XCTAssertEqual(GridGrouping.order(from: sections).map(\.id), ["sep-2", "aug-2"])
    }

    func testAFilterThatEmptiesAMonthDropsTheSection() {
        let onlySeptemberFavourites = library.filter { $0.id != "aug-2" }
        let sections = GridGrouping.sections(from: onlySeptemberFavourites, filter: .favourites)

        XCTAssertEqual(sections.map(\.month.string), ["2026-09"])
    }

    func testSectionHeadersCountTheWholeMonthNotTheFilteredSlice() {
        let sections = GridGrouping.sections(from: library, filter: .unreviewed)
        let september = sections[0]

        XCTAssertEqual(september.totalCount, 3)
        XCTAssertEqual(september.reviewedCount, 2)
        XCTAssertEqual(september.favouriteCount, 1)
        XCTAssertEqual(september.headerDetail, "2/3 reviewed · 1 ♥")
        XCTAssertEqual(september.photos.count, 1, "but only the unreviewed one is drawn")
    }

    func testTheViewerGetsExactlyTheOrderTheGridDraws() {
        for filter in GridFilter.allCases {
            let sections = GridGrouping.sections(from: library, filter: filter)
            let drawn = sections.flatMap { $0.days.flatMap(\.photos) }.map(\.id)
            XCTAssertEqual(GridGrouping.order(from: sections).map(\.id), drawn, "filter \(filter)")
        }
    }

    func testColumnRangesDifferByDevice() {
        XCTAssertEqual(GridGrouping.columnRange(regularWidth: false), 2...8)
        XCTAssertEqual(GridGrouping.columnRange(regularWidth: true), 3...12)

        XCTAssertEqual(GridGrouping.clampColumns(1, regularWidth: false), 2)
        XCTAssertEqual(GridGrouping.clampColumns(99, regularWidth: false), 8)
        XCTAssertEqual(GridGrouping.clampColumns(2, regularWidth: true), 3)
        XCTAssertEqual(GridGrouping.clampColumns(99, regularWidth: true), 12)
        XCTAssertEqual(GridGrouping.clampColumns(5, regularWidth: false), 5)
    }

    // MARK: - A month on its way

    func testAMonthOnItsWayCullsOnlyWhatHasArrivedAndIsNotLookedAt() {
        let month = [
            photo("oct-3", "2026-10-03T09:00:00.000Z"),
            photo("oct-1", "2026-10-01T09:00:00.000Z"),
            photo("oct-2", "2026-10-02T09:00:00.000Z", reviewed: true),
            photo("oct-4", "2026-10-04T09:00:00.000Z", copy: .downloading),
            photo("oct-5", "2026-10-05T09:00:00.000Z", copy: .queued),
        ]

        let ids = GridGrouping.arrivedToCull(month).map(\.id)

        XCTAssertEqual(ids, ["oct-1", "oct-3"], "arrived and not looked at, oldest first, as the Grid draws them")
    }
}

final class PhotoRowStateTests: XCTestCase {

    private func row(serverFavourite: Bool, verdict: VerdictValue?, push: PushState?) -> PhotoRow {
        PhotoRow(
            id: "x",
            scopeMonth: "2026-09",
            fileCreatedAt: .distantPast,
            localDateTime: .distantPast,
            width: 1,
            height: 1,
            serverFavorite: serverFavourite,
            favoriteAtSync: nil,
            reviewedAt: nil,
            missingSince: nil,
            copyState: .local,
            verdictValue: verdict,
            verdictPush: push
        )
    }

    func testAVerdictBeatsTheServerFlag() {
        XCTAssertTrue(row(serverFavourite: false, verdict: .favourite, push: .pending).isFavourite)
        XCTAssertFalse(row(serverFavourite: true, verdict: .notFavourite, push: .pending).isFavourite)
        XCTAssertTrue(row(serverFavourite: true, verdict: nil, push: nil).isFavourite)
        XCTAssertFalse(row(serverFavourite: false, verdict: nil, push: nil).isFavourite)
    }

    func testPendingAndPushedLookDifferent() {
        XCTAssertTrue(row(serverFavourite: false, verdict: .favourite, push: .pending).isPendingFavourite)
        XCTAssertFalse(row(serverFavourite: false, verdict: .favourite, push: .pushed).isPendingFavourite)
        XCTAssertTrue(row(serverFavourite: false, verdict: .favourite, push: .conflict).isConflicted)
    }
}
