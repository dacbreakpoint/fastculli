import XCTest
@testable import FastCulli

/// The Grid's month strip shows the months around the one on screen, not the whole library.
final class MonthNeighboursTests: XCTestCase {


    /// One photo from 1998 and two years of recent months.
    private var library: [MonthKey] {
        [MonthKey(year: 1998, month: 12)] + (1...24).map { MonthKey(year: 2025 + ($0 - 1) / 12, month: ($0 - 1) % 12 + 1) }
    }

    func testTheMonthOnScreenHasSixOnEitherSide() {
        let strip = MonthNeighbours.around(MonthKey(year: 2025, month: 12), in: library) { $0 }
        XCTAssertEqual(strip.count, 13)
        XCTAssertEqual(strip.first, MonthKey(year: 2025, month: 6))
        XCTAssertEqual(strip.last, MonthKey(year: 2026, month: 6))
        XCTAssertFalse(strip.contains(MonthKey(year: 1998, month: 12)), "the lone old photo stays out of the way")
    }

    func testAtTheNewestEndTheOlderSideGivesMore() {
        let strip = MonthNeighbours.around(MonthKey(year: 2026, month: 12), in: library) { $0 }
        XCTAssertEqual(strip.count, 13)
        XCTAssertEqual(strip.last, MonthKey(year: 2026, month: 12))
    }

    func testAnOldMonthNextToAGapStillShowsItsNeighbours() {
        let strip = MonthNeighbours.around(MonthKey(year: 1998, month: 12), in: library) { $0 }
        XCTAssertEqual(strip.first, MonthKey(year: 1998, month: 12))
        XCTAssertEqual(strip.count, 13)
    }

    func testAShortLibraryIsShownWhole() {
        let few = (1...3).map { MonthKey(year: 2026, month: $0) }
        XCTAssertEqual(MonthNeighbours.around(MonthKey(year: 2026, month: 2), in: few) { $0 }, few)
    }
}
