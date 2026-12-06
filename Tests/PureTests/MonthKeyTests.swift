import XCTest
@testable import FastCulli

final class MonthKeyTests: XCTestCase {

    func testParsesAndPrints() {
        let key = MonthKey("2026-09")
        XCTAssertEqual(key?.year, 2026)
        XCTAssertEqual(key?.month, 9)
        XCTAssertEqual(key?.string, "2026-09")
        XCTAssertNil(MonthKey("2026-13"))
        XCTAssertNil(MonthKey("2026-9"))
        XCTAssertNil(MonthKey("nonsense"))
    }

    func testAdvancesAcrossYearBoundaries() {
        XCTAssertEqual(MonthKey(year: 2026, month: 1).advanced(byMonths: -1).string, "2025-12")
        XCTAssertEqual(MonthKey(year: 2026, month: 12).advanced(byMonths: 1).string, "2027-01")
        XCTAssertEqual(MonthKey(year: 2026, month: 3).advanced(byMonths: -14).string, "2025-01")
    }

    func testBoundsAreUTCAndHalfOpen() {
        let september = MonthKey(year: 2026, month: 9)
        XCTAssertEqual(ImmichDateFormat.write(september.startUTC), "2026-09-01T00:00:00.000Z")
        XCTAssertEqual(ImmichDateFormat.write(september.endUTC), "2026-10-01T00:00:00.000Z")
        XCTAssertEqual(MonthKey(utcOf: september.startUTC), september)
        XCTAssertEqual(MonthKey(utcOf: september.endUTC.addingTimeInterval(-1)), september)
        XCTAssertEqual(MonthKey(utcOf: september.endUTC), MonthKey(year: 2026, month: 10))
    }

    func testWindowIsNewestFirstAndCountedInclusiveOfThisMonth() {
        let now = ImmichDateFormat.read("2026-09-20T12:00:00.000Z")!
        let window = MonthKey.recent(months: 3, now: now, calendar: .utc)
        XCTAssertEqual(window.map(\.string), ["2026-09", "2026-08", "2026-07"])
        XCTAssertEqual(MonthKey.recent(months: 1, now: now, calendar: .utc).map(\.string), ["2026-09"])
        XCTAssertEqual(MonthKey.recent(months: 0, now: now, calendar: .utc), [])
        XCTAssertEqual(MonthKey.recent(months: 24, now: now, calendar: .utc).count, 24)
        XCTAssertEqual(MonthKey.recent(months: 24, now: now, calendar: .utc).last?.string, "2024-10")
    }
}
