import XCTest
@testable import FastCulli

/// The ribbon as numbers. Today is September 2026 and the library starts in January 2026, as in
/// Concept 1: June culled and gone, July arriving, August done and still here, September in
/// progress.
final class RibbonModelTests: XCTestCase {

    private let today = MonthKey(year: 2026, month: 9)
    private let september = MonthKey(year: 2026, month: 9)
    private let august = MonthKey(year: 2026, month: 8)
    private let july = MonthKey(year: 2026, month: 7)
    private let june = MonthKey(year: 2026, month: 6)
    private let may = MonthKey(year: 2026, month: 5)
    private let march = MonthKey(year: 2026, month: 3)
    private let january = MonthKey(year: 2026, month: 1)
    private let december = MonthKey(year: 2025, month: 12)

    private func summary(
        _ month: MonthKey,
        serverCount: Int?,
        assetCount: Int,
        reviewable: Int? = nil,
        local: Int,
        unreviewedLocal: Int? = nil,
        queued: Int = 0,
        failed: Int = 0,
        reviewed: Int = 0,
        favourites: Int = 0,
        pending: Int = 0,
        bytes: Int = 0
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
            missingCount: 0,
            bytes: bytes,
            lastReviewedAt: nil
        )
    }

    /// The six frames' library: January is the oldest counted month, September is today.
    private func mockupModel(
        downloading: Set<MonthKey> = [],
        picked: [MonthKey] = []
    ) -> RibbonModel {
        let summaries = [
            summary(september, serverCount: 340, assetCount: 340, local: 340, reviewed: 120, favourites: 41, bytes: 95_000_000),
            summary(august, serverCount: 512, assetCount: 512, local: 512, reviewed: 512, favourites: 63, bytes: 143_000_000),
            summary(july, serverCount: 288, assetCount: 288, local: 0),
            summary(june, serverCount: 410, assetCount: 410, local: 0, reviewed: 410, favourites: 58),
        ]
        let counts = [
            MonthCount(month: june, serverCount: 410, countedAt: .distantPast),
            MonthCount(month: may, serverCount: 620, countedAt: .distantPast),
            MonthCount(month: march, serverCount: 230, countedAt: .distantPast),
            MonthCount(month: january, serverCount: 90, countedAt: .distantPast),
        ]
        return RibbonModel(
            today: today,
            summaries: summaries,
            counts: counts,
            downloading: downloading,
            picked: picked
        )
    }

    // MARK: - Range

    func testColumnsRunFromTheOldestKnownMonthToTodayWithoutGaps() {
        let model = mockupModel()

        XCTAssertEqual(model.oldest, january)
        XCTAssertEqual(model.columns.count, 9, "January through September")
        XCTAssertEqual(model.columns.first?.month, january)
        XCTAssertEqual(model.columns.last?.month, september, "today is always the rightmost column")
        XCTAssertEqual(model.columns.map(\.month), model.columns.map(\.month).sorted())
        XCTAssertEqual(model.total, 340 + 512 + 288 + 410 + 620 + 230 + 90)
    }

    func testAScopeOlderThanEveryCountedMonthWidensTheRibbon() {
        let model = RibbonModel(
            today: today,
            summaries: [summary(december, serverCount: 12, assetCount: 12, local: 12)],
            counts: [MonthCount(month: august, serverCount: 5, countedAt: .distantPast)]
        )

        XCTAssertEqual(model.oldest, december)
        XCTAssertEqual(model.columns.first?.month, december)
        XCTAssertEqual(model.columns.count, 10, "December 2025 through September 2026")
    }

    func testNothingKnownIsOneColumn() {
        let model = RibbonModel(today: today, summaries: [], counts: [])

        XCTAssertNil(model.oldest)
        XCTAssertEqual(model.columns.map(\.month), [today])
        XCTAssertEqual(model.total, 0)
    }

    // MARK: - Counts and fills

    func testCountsComeFromTheScopeFirstAndTheCacheOtherwise() {
        let model = mockupModel()

        XCTAssertEqual(model.column(for: september)?.total, 340)
        XCTAssertEqual(model.column(for: may)?.total, 620, "never picked: the cache knows")
        XCTAssertNil(model.column(for: MonthKey(year: 2026, month: 4))?.total, "never counted: unknown")
        XCTAssertEqual(model.column(for: september)?.local, 340)
        XCTAssertEqual(model.column(for: september)?.reviewed, 120)
        XCTAssertEqual(model.column(for: september)?.hearted, 41)
        XCTAssertEqual(model.column(for: september)?.bytes, 95_000_000)
    }

    func testTheFillRisesWithProgressAndADoneMonthIsFull() {
        let model = mockupModel()
        let september = model.column(for: september)!
        let august = model.column(for: august)!

        XCTAssertEqual(september.heartedFraction, 41.0 / 340.0, accuracy: 0.0001)
        XCTAssertEqual(september.seenFraction, (120.0 - 41.0) / 340.0, accuracy: 0.0001)
        XCTAssertEqual(august.heartedFraction + august.seenFraction, 1, accuracy: 0.0001, "fully looked at is a full bar")
        XCTAssertEqual(model.column(for: july)!.heartedFraction, 0, "no hearts known yet")
    }

    func testHeartsImmichAlreadyHoldsDrawBeforeTheMonthIsOpened() {
        let model = RibbonModel(
            today: today,
            summaries: [summary(september, serverCount: 12, assetCount: 12, local: 12, reviewed: 1, favourites: 3)],
            counts: []
        )
        let column = model.column(for: september)!

        XCTAssertEqual(column.heartedFraction, 3.0 / 12.0, accuracy: 0.0001, "a heart is a heart wherever it came from")
        XCTAssertEqual(column.seenFraction, 0, accuracy: 0.0001, "looked at never overlaps the hearts")
    }

    func testAMonthNobodyHasOpenedDrawsTheHeartsImmichHoldsFromTheCache() {
        let model = RibbonModel(
            today: today,
            summaries: [summary(july, serverCount: nil, assetCount: 0, local: 0)],
            counts: [
                MonthCount(month: may, serverCount: 620, favouriteCount: 62, countedAt: .distantPast),
                MonthCount(month: july, serverCount: 288, favouriteCount: 12, countedAt: .distantPast),
            ]
        )

        XCTAssertEqual(model.column(for: may)?.hearted, 62, "never picked: the cache knows the hearts")
        XCTAssertEqual(model.column(for: may)!.heartedFraction, 62.0 / 620.0, accuracy: 0.0001)
        XCTAssertEqual(model.column(for: july)?.hearted, 12, "picked but not walked yet: still the cache")
        XCTAssertEqual(model.column(for: july)?.total, 288)
    }

    func testTheTallestMonthSetsTheScaleAndNoTwoSizesDrawTheSame() {
        // A real phone's shape: two hundred old months of about a hundred, two years between
        // 200 and 1,800, and one import month of 3,352. Against the tallest, with a square
        // root, the big recent months keep their order and a month of a hundred is still a bar.
        var counts = (0..<200).map { MonthCount(month: MonthKey(year: 1999, month: 1).advanced(byMonths: $0), serverCount: 90 + $0 % 20, countedAt: .distantPast) }
        let recent = [207, 632, 1770, 438, 619, 948, 577, 173, 394, 877, 1023, 1847, 557, 853]
        for (offset, size) in recent.enumerated() {
            counts.append(MonthCount(month: MonthKey(year: 2025, month: 1).advanced(byMonths: offset), serverCount: size, countedAt: .distantPast))
        }
        counts.append(MonthCount(month: MonthKey(year: 2024, month: 8), serverCount: 3_352, countedAt: .distantPast))
        let model = RibbonModel(today: MonthKey(year: 2026, month: 3), summaries: [], counts: counts)

        XCTAssertEqual(RibbonModel.referenceHeight(counts.map(\.serverCount)), 3_352, "the tallest month is the reference, not a percentile")
        XCTAssertEqual(model.column(for: MonthKey(year: 2024, month: 8))?.heightFraction, 1, "the import fills the chart")
        let fractions = recent.enumerated().map { model.column(for: MonthKey(year: 2025, month: 1).advanced(byMonths: $0.offset))!.heightFraction }
        XCTAssertEqual(Set(fractions).count, recent.count, "fourteen different sizes are fourteen different heights; nothing clamps")
        XCTAssertEqual(fractions[2], (1770.0 / 3352.0).squareRoot(), accuracy: 0.0001)
        XCTAssertGreaterThan(model.column(for: MonthKey(year: 1999, month: 1))?.heightFraction ?? 0, 0.15, "a month of ninety is still a bar against three thousand")
        XCTAssertEqual(model.totalHearts, 0)
    }

    // MARK: - Gaps

    func testARunOfEmptyMonthsFoldsIntoOneGapAndShortRunsDoNot() {
        // 1970: 33 photos, then nothing until November 1997, then a two-month hole before 2026.
        let old = MonthKey(year: 1970, month: 3)
        let resume = MonthKey(year: 1997, month: 11)
        var counts: [MonthCount] = [MonthCount(month: old, serverCount: 33, countedAt: .distantPast)]
        var cursor = old.advanced(byMonths: 1)
        while cursor < resume {
            counts.append(MonthCount(month: cursor, serverCount: 0, countedAt: .distantPast))
            cursor = cursor.advanced(byMonths: 1)
        }
        counts.append(MonthCount(month: resume, serverCount: 1, countedAt: .distantPast))
        counts.append(MonthCount(month: MonthKey(year: 2026, month: 6), serverCount: 0, countedAt: .distantPast))
        counts.append(MonthCount(month: MonthKey(year: 2026, month: 7), serverCount: 0, countedAt: .distantPast))
        counts.append(MonthCount(month: MonthKey(year: 2026, month: 8), serverCount: 5, countedAt: .distantPast))
        counts.append(MonthCount(month: september, serverCount: 9, countedAt: .distantPast))

        let model = RibbonModel(today: today, summaries: [], counts: counts)

        XCTAssertEqual(model.columns.count, 679, "every month is still a column for lookups")
        guard case .column(let first) = model.items[0], case .gap(let gap) = model.items[1], case .column(let after) = model.items[2] else {
            return XCTFail("expected 1970, a gap, then November 1997; got \(model.items.prefix(3))")
        }
        XCTAssertEqual(first.month, old)
        XCTAssertEqual(gap.from, MonthKey(year: 1970, month: 4))
        XCTAssertEqual(gap.to, MonthKey(year: 1997, month: 10))
        XCTAssertEqual(gap.months, 331)
        XCTAssertEqual(gap.label, "27 yrs")
        XCTAssertTrue(gap.accessibilityLabel.hasPrefix("27 years with no photos, April 1970 to October 1997"))
        XCTAssertEqual(after.month, resume)
        XCTAssertTrue(after.showsYear, "the first month after a gap says its year")

        // June and July 2026 are only two empty months: they stay as columns, hollow.
        XCTAssertTrue(model.items.contains { if case .column(let c) = $0 { return c.month == MonthKey(year: 2026, month: 6) } else { return false } })
        XCTAssertEqual(model.items.filter { if case .gap = $0 { return true } else { return false } }.count, 1, "December 1997 to May 2026 have no rows at all: unknown, not empty, so they stay columns")
    }

    func testUnknownLocalAndPickedMonthsNeverFold() {
        let counts = (1...6).map { MonthCount(month: MonthKey(year: 2026, month: $0), serverCount: 0, countedAt: .distantPast) }
        let model = RibbonModel(
            today: today,
            summaries: [summary(MonthKey(year: 2026, month: 3), serverCount: 0, assetCount: 0, local: 0)],
            counts: counts,
            picked: [MonthKey(year: 2026, month: 3)]
        )

        // January–February fold? Only two: no. March is picked: never. April–June: three, fold.
        let gaps = model.items.compactMap { if case .gap(let g) = $0 { return g } else { return nil } }
        XCTAssertEqual(gaps.map(\.from), [MonthKey(year: 2026, month: 4)])
        XCTAssertEqual(gaps.first?.months, 3)
        XCTAssertEqual(gaps.first?.label, "3 mo")
        // July–September have no count at all: unknown is not empty, so they stay columns.
        XCTAssertTrue(model.items.contains { if case .column(let c) = $0 { return c.month == MonthKey(year: 2026, month: 7) } else { return false } })
    }

    func testAZeroTheSyncWroteOntoAMonthWithPhotosIsNotACount() {
        let model = RibbonModel(
            today: today,
            summaries: [
                summary(august, serverCount: 0, assetCount: 632, local: 632, reviewed: 632, favourites: 149),
                summary(september, serverCount: 0, assetCount: 207, local: 207, reviewed: 24, favourites: 5),
            ],
            counts: [MonthCount(month: august, serverCount: 632, countedAt: .distantPast)]
        )

        XCTAssertEqual(model.column(for: august)?.total, 632, "the photos in the database are the count")
        XCTAssertEqual(model.column(for: august)!.heartedFraction + model.column(for: august)!.seenFraction, 1, accuracy: 0.0001)
        XCTAssertEqual(model.column(for: september)?.total, 207)
        XCTAssertEqual(model.column(for: september)!.heightFraction, (207.0 / 632.0).squareRoot(), accuracy: 0.0001)
        XCTAssertEqual(model.total, 839)
    }

    func testHeightsAreASquareRootAgainstTheTallestKnownMonthWithAFloorForTheUnknown() {
        let model = mockupModel()

        XCTAssertEqual(model.column(for: may)?.heightFraction ?? 0, 1, accuracy: 0.0001, "May's 620 is the tallest")
        XCTAssertEqual(model.column(for: september)?.heightFraction ?? 0, (340.0 / 620.0).squareRoot(), accuracy: 0.0001, "a square root, so small months stay readable")
        XCTAssertEqual(model.column(for: MonthKey(year: 2026, month: 4))?.heightFraction, RibbonModel.minimumHeight)
        for column in model.columns {
            XCTAssertGreaterThanOrEqual(column.heightFraction, RibbonModel.minimumHeight)
            XCTAssertLessThanOrEqual(column.heightFraction, 1)
        }
    }

    // MARK: - The four questions a bar answers

    func testTheShelfSaysWhatIsOnThisPhone() {
        let model = mockupModel(downloading: [july])

        XCTAssertTrue(model.column(for: september)!.isLocal)
        XCTAssertTrue(model.column(for: august)!.isLocal)
        XCTAssertFalse(model.column(for: july)!.isLocal)
        XCTAssertTrue(model.column(for: july)!.isDownloading, "a dashed shelf while it arrives")
        XCTAssertFalse(model.column(for: august)!.isDownloading)
        XCTAssertFalse(model.column(for: may)!.isLocal, "never picked, nothing here")
    }

    func testDoneAndGoneComeFromTheScopeSummary() {
        let model = mockupModel()

        XCTAssertTrue(model.column(for: august)!.isDone, "fully looked at and nothing to push")
        XCTAssertFalse(model.column(for: august)!.isGone, "the previews are still here")
        XCTAssertTrue(model.column(for: june)!.isDone)
        XCTAssertTrue(model.column(for: june)!.isGone, "culled and given back")
        XCTAssertEqual(model.column(for: june)!.hearted, 58, "the hearts survive the discard")
        XCTAssertFalse(model.column(for: september)!.isDone, "only 120 of 340 looked at")
        XCTAssertFalse(model.column(for: july)!.isDone)
    }

    func testADoneMonthWithAVerdictStillToPushIsNotDone() {
        let model = RibbonModel(
            today: today,
            summaries: [summary(august, serverCount: 512, assetCount: 512, local: 512, reviewed: 512, favourites: 63, pending: 12)],
            counts: []
        )

        XCTAssertFalse(model.column(for: august)!.isDone)
        XCTAssertEqual(model.column(for: august)!.pending, 12)
    }

    func testPickedMonthsGetTheRing() {
        let model = mockupModel(picked: [july, june])

        XCTAssertTrue(model.column(for: july)!.isPicked)
        XCTAssertTrue(model.column(for: june)!.isPicked)
        XCTAssertFalse(model.column(for: august)!.isPicked)
    }

    // MARK: - Year labels

    func testTheYearIsWrittenOnJanuaryAndOnTheOldestColumn() {
        let model = RibbonModel(
            today: today,
            summaries: [],
            counts: [MonthCount(month: MonthKey(year: 2025, month: 11), serverCount: 4, countedAt: .distantPast)]
        )

        let withYear = model.columns.filter(\.showsYear).map(\.month.string)
        XCTAssertEqual(withYear, ["2025-11", "2026-01"], "the oldest column, then every January")
    }

    func testTheOldestColumnShowsItsYearEvenWhenItIsJanuary() {
        let model = mockupModel()

        XCTAssertEqual(model.columns.filter(\.showsYear).map(\.month.string), ["2026-01"])
    }

    func testPartiallyDownloadedMonthsAreFlaggedWithoutAffectingTidiedMonthsWithNewPhotos() {
        let model = RibbonModel(
            today: today,
            summaries: [
                summary(september, serverCount: 5, assetCount: 5, local: 1, unreviewedLocal: 1, reviewed: 4),
                summary(august, serverCount: 500, assetCount: 500, local: 180, unreviewedLocal: 180, failed: 320),
                summary(july, serverCount: 300, assetCount: 300, local: 120, unreviewedLocal: 120, queued: 180),
                summary(june, serverCount: 200, assetCount: 200, local: 200, reviewed: 0),
            ],
            counts: []
        )

        XCTAssertFalse(model.column(for: september)!.isPartiallyLocal, "tidied month with 1 newly arrived photo is complete")
        XCTAssertTrue(model.column(for: august)!.isPartiallyLocal, "failed previews keep the month marked partial")
        XCTAssertTrue(model.column(for: july)!.isPartiallyLocal, "queued previews keep the month marked partial")
        XCTAssertFalse(model.column(for: june)!.isPartiallyLocal, "fully downloaded month is not partial")
    }
}
