import GRDB
import XCTest
@testable import FastCulli

/// A month that is culled while it comes down: what is here, what is on the way, and the
/// signal a Session and the Grid get when the next previews land.
final class MonthArrivalsTests: EngineTestCase {

    private func downloadEngine() -> DownloadEngine {
        DownloadEngine(
            client: client(),
            database: database,
            repository: repository,
            fileStore: fileStore,
            space: space,
            dateSource: dateSource,
            backoff: { _ in }
        )
    }

    /// Six photos walked and queued, nothing downloaded yet.
    private func queueOneMonth() async throws -> DownloadEngine {
        seedAssets(month: thisMonth, count: 6)
        try await pick([thisMonth])
        _ = try await Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).enumerate(thisMonth)
        let engine = downloadEngine()
        _ = try await engine.enqueue(months: [thisMonth])
        return engine
    }

    private func setState(_ state: CopyState, for ids: [String]) async throws {
        try await database.writer.write { db in
            for id in ids {
                try db.execute(sql: "UPDATE localCopy SET state = ? WHERE assetId = ?", arguments: [state.rawValue, id])
            }
        }
    }

    func testAQueuedMonthIsAllOnItsWay() async throws {
        _ = try await queueOneMonth()

        let arrivals = try await repository.arrivals(in: thisMonth)

        XCTAssertEqual(arrivals, MonthArrivals(here: 0, onTheWay: 6))
        XCTAssertTrue(arrivals.isArriving)
        XCTAssertEqual(arrivals.total, 6)
    }

    func testAPreviewParkedAfterItsLastAttemptIsNotOnItsWay() async throws {
        seedAssets(month: thisMonth, count: 4)
        try await pick([thisMonth])
        _ = try await Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).enumerate(thisMonth)
        server.inject(.status(500), forPathContaining: "2026-09-03/thumbnail")
        let engine = downloadEngine()
        _ = try await engine.enqueue(months: [thisMonth])
        _ = await engine.run(months: [thisMonth])

        let arrivals = try await repository.arrivals(in: thisMonth)

        XCTAssertEqual(arrivals, MonthArrivals(here: 3, onTheWay: 0), "it only comes down through Retry failed")
        XCTAssertFalse(arrivals.isArriving, "so a Session at the end does not wait for it")
        let rows = try await repository.photos(in: [thisMonth])
        XCTAssertEqual(rows.filter(\.isOnItsWay).map(\.id), [], "and the Grid draws no dashed square for it")
        XCTAssertEqual(rows.first { $0.id == "2026-09-03" }?.copyParked, true)
    }

    func testPartWayThroughCountsBothSides() async throws {
        _ = try await queueOneMonth()
        try await setState(.local, for: ["2026-09-00", "2026-09-01"])
        try await setState(.downloading, for: ["2026-09-02"])

        let arrivals = try await repository.arrivals(in: thisMonth)

        XCTAssertEqual(arrivals, MonthArrivals(here: 2, onTheWay: 4))
        let here = try await repository.photos(in: [thisMonth], localOnly: true).map(\.id)
        XCTAssertEqual(here, ["2026-09-00", "2026-09-01"], "and those two are what a Session can walk")
    }

    func testADownloadedMonthHasNothingOnItsWay() async throws {
        let engine = try await queueOneMonth()
        _ = await engine.run(months: [thisMonth])

        let arrivals = try await repository.arrivals(in: thisMonth)

        XCTAssertEqual(arrivals, MonthArrivals(here: 6, onTheWay: 0))
        XCTAssertFalse(arrivals.isArriving)
    }

    func testAMonthNobodyDownloadedIsNone() async throws {
        let arrivals = try await repository.arrivals(in: lastMonth)
        XCTAssertEqual(arrivals, .none)
    }

    /// The watch starts with how the month stands and speaks again when a preview lands, which
    /// is what lets the catch-up card step aside.
    func testWatchingHearsEveryPreviewThatLands() async throws {
        _ = try await queueOneMonth()
        try await setState(.local, for: ["2026-09-00"])

        var seen: [MonthArrivals] = []
        let watch = Task { @MainActor in
            for try await value in repository.watchArrivals(in: thisMonth) {
                seen.append(value)
                if value.here == 3 { break }
            }
        }
        await waitUntil({ seen.count == 1 }, "the first value is the month as it stands")
        XCTAssertEqual(seen.first, MonthArrivals(here: 1, onTheWay: 5))

        try await setState(.local, for: ["2026-09-01"])
        await waitUntil({ seen.last?.here == 2 }, "a preview landed")
        try await setState(.local, for: ["2026-09-02"])
        await waitUntil({ seen.last?.here == 3 }, "and another")

        _ = try await watch.value
        XCTAssertEqual(seen.last, MonthArrivals(here: 3, onTheWay: 3))
    }
}
