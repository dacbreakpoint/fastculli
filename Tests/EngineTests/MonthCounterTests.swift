import Foundation
import GRDB
import XCTest
@testable import FastCulli

/// The monthCount cache, filled through the fake server with real GRDB in a temp database.
/// Today is 20 September 2026, so "every month from the oldest to today" is a fixed list.
///
/// The library is counted in two timeline calls; a server without them is counted month by
/// month with statistics, which the second half of this file covers.
@MainActor
final class MonthCounterTests: EngineTestCase {

    private let june = MonthKey(year: 2026, month: 6)
    private let may = MonthKey(year: 2026, month: 5)
    private let january = MonthKey(year: 2026, month: 1)
    private let december = MonthKey(year: 2025, month: 12)

    private func counter(dateSource: DateSource? = nil) -> MonthCounter {
        MonthCounter(
            client: client(),
            repository: Repository(database: database, dateSource: dateSource ?? self.dateSource),
            dateSource: dateSource ?? self.dateSource
        )
    }

    private func bucketRequests() -> [FakeImmichServer.RecordedRequest] {
        server.requests(matching: "/api/timeline/buckets")
    }

    private func statisticsRequests() -> Int {
        server.requests(matching: "/api/search/statistics").count
    }

    private func metadataRequests() -> [FakeImmichServer.RecordedRequest] {
        server.requests(matching: "/api/search/metadata")
    }

    /// The server has no timeline buckets: the month-by-month path.
    private func serverWithoutBuckets() {
        server.inject(.status(404), forPathContaining: "/api/timeline/buckets")
    }

    // MARK: - Two calls for the whole library

    func testTheWholeLibraryIsCountedInTwoCalls() async throws {
        seedAssets(month: december, count: 2)
        seedAssets(month: june, count: 7, favouriteEvery: 3)
        seedAssets(month: may, count: 3)

        let report = try await counter().run(online: true)

        XCTAssertTrue(report.usedBuckets)
        XCTAssertEqual(report.oldest, december)
        XCTAssertEqual(report.counted.count, 10, "December 2025 through September 2026")
        XCTAssertEqual(report.counted.first, thisMonth)
        XCTAssertEqual(report.counted.last, december)
        XCTAssertEqual(report.total, 12)

        let buckets = bucketRequests()
        XCTAssertEqual(buckets.count, 2, "one for the sizes, one for the hearts")
        XCTAssertTrue(buckets.allSatisfy { ($0.query ?? "").contains("visibility=timeline") })
        XCTAssertEqual(buckets.filter { ($0.query ?? "").contains("isFavorite=true") }.count, 1)
        XCTAssertEqual(statisticsRequests(), 0, "no month is asked about on its own")
        XCTAssertTrue(metadataRequests().isEmpty, "counting never enumerates")
        XCTAssertTrue(server.requests(matching: "/thumbnail").isEmpty, "counting never downloads")

        let rows = try await repository.monthCounts()
        XCTAssertEqual(rows.count, 10)
        XCTAssertEqual(rows.first { $0.key == june }?.serverCount, 7)
        XCTAssertEqual(rows.first { $0.key == june }?.favouriteCount, 3, "hearts per month come from the second call")
        XCTAssertEqual(rows.first { $0.key == may }?.serverCount, 3)
        XCTAssertEqual(rows.first { $0.key == may }?.favouriteCount, 0)
        XCTAssertEqual(
            rows.first { $0.key == january }?.serverCount, 0,
            "an empty month between the oldest and today gets a row, so the ribbon knows it is empty"
        )
        XCTAssertEqual(rows.map(\.countedAt), Array(repeating: now, count: 10))
    }

    func testAnEmptyServerHasNothingToCount() async throws {
        let report = try await counter().run(online: true)

        XCTAssertNil(report.oldest)
        XCTAssertEqual(report.counted, [])
        XCTAssertEqual(report.total, 0)
        XCTAssertEqual(bucketRequests().count, 2)
    }

    func testASecondRunWithinADayCountsNothingAgain() async throws {
        seedAssets(month: june, count: 7)
        try await counter().run(online: true)
        server.resetRecording()

        let report = try await counter().run(online: true)

        XCTAssertEqual(report.counted, [])
        XCTAssertEqual(bucketRequests().count, 0)
        XCTAssertEqual(statisticsRequests(), 0)
        let rows = try await repository.monthCounts()
        XCTAssertEqual(rows.count, 4, "June through September")
    }

    func testARowOlderThanADayIsCountedAgain() async throws {
        seedAssets(month: june, count: 7)
        try await counter().run(online: true)
        server.resetRecording()

        let tomorrow = DateSource.fixed(now.addingTimeInterval(MonthCounter.maxAge + 60))
        let report = try await counter(dateSource: tomorrow).run(online: true)

        XCTAssertEqual(report.counted.count, 4)
        XCTAssertEqual(bucketRequests().count, 2)
        let row = try await repository.monthCount(june)
        XCTAssertEqual(row?.countedAt, tomorrow.now())
    }

    func testANewMonthStartingIsEnoughToCountAgain() async throws {
        seedAssets(month: june, count: 7)
        try await counter().run(online: true)
        server.resetRecording()

        // Only an hour later, but the calendar has turned: October has no row yet.
        let october = DateSource.fixed(ImmichDateFormat.read("2026-10-01T01:00:00.000Z")!)
        let report = try await counter(dateSource: october).run(online: true)

        XCTAssertEqual(bucketRequests().count, 2)
        XCTAssertEqual(report.counted.first, MonthKey(year: 2026, month: 10))
        let rows = try await repository.monthCounts()
        XCTAssertEqual(rows.first { $0.key == MonthKey(year: 2026, month: 10) }?.serverCount, 0)
    }

    func testOfflineAsksNothingAndKeepsWhatItHas() async throws {
        seedAssets(month: june, count: 7)

        let report = try await counter().run(online: false)

        XCTAssertTrue(report.skippedOffline)
        XCTAssertEqual(bucketRequests().count, 0)
        XCTAssertEqual(statisticsRequests(), 0)
        let rows = try await repository.monthCounts()
        XCTAssertEqual(rows, [])
    }

    func testFillsTheServerCountOfAPickedMonthFromTheCache() async throws {
        seedAssets(month: thisMonth, count: 12)
        try await pick([thisMonth])
        let before = try await repository.scope(thisMonth)
        XCTAssertNil(before?.serverCount)

        let report = try await counter().run(online: true)

        XCTAssertEqual(report.scopesFilled, [thisMonth])
        let after = try await repository.scope(thisMonth)
        XCTAssertEqual(after?.serverCount, 12)
        XCTAssertNil(after?.enumeratedAt, "a count is not an enumeration")
        XCTAssertEqual(statisticsRequests(), 0, "the cache row answers; no request of its own")

        server.resetRecording()
        try await counter().run(online: true)
        XCTAssertEqual(statisticsRequests(), 0, "a counted Scope is not asked again")
        XCTAssertEqual(bucketRequests().count, 0)
    }

    func testAPickedMonthOutsideTheCacheIsCountedOnItsOwn() async throws {
        // Nothing on the server, so the cache is empty; a picked month still gets its count.
        try await pick([thisMonth])

        let report = try await counter().run(online: true)

        XCTAssertEqual(report.scopesFilled, [thisMonth])
        let scope = try await repository.scope(thisMonth)
        XCTAssertEqual(scope?.serverCount, 0)
        XCTAssertEqual(statisticsRequests(), 1)
    }

    func testTheCacheSurvivesReopeningTheDatabase() async throws {
        seedAssets(month: june, count: 7, favouriteEvery: 7)
        try await counter().run(online: true)

        let reopened = try AppDatabase.onDisk(at: tempRoot.appendingPathComponent("db.sqlite"))
        let rows = try await Repository(database: reopened, dateSource: dateSource).monthCounts()
        XCTAssertEqual(rows.first { $0.key == june }?.serverCount, 7)
        XCTAssertEqual(rows.first { $0.key == june }?.favouriteCount, 1)
    }

    func testAServerThatCannotBeReachedIsNotCountedTheSlowWay() async throws {
        seedAssets(month: june, count: 7)
        server.inject(.transportError, forPathContaining: "/api/timeline/buckets")

        do {
            _ = try await counter().run(online: true)
            XCTFail("a server that does not answer is an error, not a reason to send 600 requests")
        } catch let error as ImmichError {
            XCTAssertTrue(error.isTransport)
        }
        XCTAssertEqual(statisticsRequests(), 0)
    }

    // MARK: - A server without timeline buckets

    func testWithoutBucketsTheOldestPhotoSaysHowFarBackTheMonthsGo() async throws {
        serverWithoutBuckets()
        seedAssets(month: december, count: 2)
        seedAssets(month: june, count: 7)

        let oldest = try await counter().oldestMonth()

        XCTAssertEqual(oldest, december)
        let asked = metadataRequests()
        XCTAssertEqual(asked.count, 1, "one row is enough")
        XCTAssertEqual(asked.first?.bodyJSON?["size"] as? Int, 1)
        let orderBy = asked.first?.bodyJSON?["orderBy"] as? [String: Any]
        XCTAssertEqual(orderBy?["field"] as? String, "fileCreatedAt")
        XCTAssertEqual(orderBy?["direction"] as? String, "asc")
    }

    func testWithoutBucketsEveryMonthIsCountedNewestFirstAndTheFallbackIsLogged() async throws {
        serverWithoutBuckets()
        seedAssets(month: december, count: 2)
        seedAssets(month: june, count: 7)
        seedAssets(month: may, count: 3)

        let report = try await counter().run(online: true)

        XCTAssertFalse(report.usedBuckets)
        XCTAssertEqual(report.oldest, december)
        XCTAssertEqual(report.counted.count, 10)
        XCTAssertEqual(report.counted.first, thisMonth, "the end the user is looking at first")
        XCTAssertEqual(report.total, 12)
        XCTAssertEqual(bucketRequests().count, 1, "asked once, answered 404, not asked twice")
        XCTAssertEqual(statisticsRequests(), 10)
        XCTAssertEqual(metadataRequests().count, 1)

        let rows = try await repository.monthCounts()
        XCTAssertEqual(rows.first { $0.key == june }?.serverCount, 7)
        XCTAssertEqual(rows.first { $0.key == june }?.favouriteCount, 0, "statistics cannot say")
        XCTAssertEqual(rows.first { $0.key == january }?.serverCount, 0)

        let log = try await repository.recentLog(limit: 20)
        XCTAssertTrue(log.contains { $0.message.hasPrefix("Counting month by month") }, "\(log.map(\.message))")
    }

    func testWithoutBucketsEachRowIsSavedAsItComesBackSoTheRibbonFillsProgressively() async throws {
        serverWithoutBuckets()
        seedAssets(month: december, count: 2)
        // The fourth month asked about fails; the three counted before it are already saved.
        server.inject(.status(500), forPathContaining: "/api/search/statistics", after: 3)

        var threw = false
        do {
            _ = try await counter().run(online: true)
        } catch {
            threw = true
        }

        XCTAssertTrue(threw, "the run gives up when the server stops answering")
        let rows = try await repository.monthCounts()
        XCTAssertEqual(rows.map(\.month), ["2026-09", "2026-08", "2026-07"], "what was counted is kept")
    }

    func testWithoutBucketsAPickedMonthIsCountedWithStatistics() async throws {
        serverWithoutBuckets()
        seedAssets(month: thisMonth, count: 12)
        try await pick([thisMonth])

        let report = try await counter().run(online: true)

        XCTAssertEqual(report.scopesFilled, [thisMonth])
        let scope = try await repository.scope(thisMonth)
        XCTAssertEqual(scope?.serverCount, 12)
        XCTAssertEqual(statisticsRequests(), 1, "September's cache row was written by the same run, so the Scope reads it")
    }
}
