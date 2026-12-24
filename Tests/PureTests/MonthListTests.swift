import XCTest
@testable import FastCulli

/// The one sentence each month says in the list Home shows at accessibility text sizes: the
/// answer the ribbon's glyph and outline give, written out.
final class MonthListTests: XCTestCase {

    private func column(
        total: Int? = 340,
        local: Int = 0,
        reviewed: Int = 0,
        partiallyLocal: Bool = false,
        downloading: Bool = false,
        waiting: Bool = false,
        done: Bool = false,
        gone: Bool = false
    ) -> RibbonColumn {
        RibbonColumn(
            month: MonthKey(year: 2026, month: 9),
            total: total,
            local: local,
            reviewed: reviewed,
            hearted: 0,
            pending: 0,
            bytes: 0,
            isLocal: local > 0,
            isPartiallyLocal: partiallyLocal,
            isDownloading: downloading,
            isWaiting: waiting,
            isDone: done,
            isGone: gone,
            isPicked: false,
            showsYear: false,
            heightFraction: 1
        )
    }

    func testEachStateOfAMonthHasItsOwnSentence() {
        XCTAssertEqual(column().listSentence, "340 photos on Immich, not on this phone.")
        XCTAssertEqual(column(local: 88, downloading: true).listSentence, "Downloading, 88 of 340 here.")
        XCTAssertEqual(column(local: 88, waiting: true).listSentence, "Waits for the network, 88 of 340 here.")
        XCTAssertEqual(column(local: 88, partiallyLocal: true).listSentence, "Partially downloaded, 88 of 340 here.")
        XCTAssertEqual(column(local: 340).listSentence, "340 photos on this phone, nothing looked at yet.")
        XCTAssertEqual(column(local: 340, reviewed: 120).listSentence, "120 of 340 looked at.")
        XCTAssertEqual(column(local: 340, reviewed: 340, done: true).listSentence, "Culled. The previews are still on this phone.")
        XCTAssertEqual(column(reviewed: 340, done: true, gone: true).listSentence, "Culled. The previews have gone back.")
        XCTAssertEqual(column(total: 0).listSentence, "No photos yet.")
    }
}
