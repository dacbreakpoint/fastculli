import XCTest
import GRDB
@testable import FastCulli

/// The Grid reads one joined row per photo. These prove the join says what the badges draw.
final class GridDataTests: EngineTestCase {

    private func downloadOneMonth(count: Int, favouriteEvery: Int? = nil) async throws {
        seedAssets(month: thisMonth, count: count, favouriteEvery: favouriteEvery)
        try await pick([thisMonth])
        _ = try await Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).enumerate(thisMonth)
        let engine = DownloadEngine(
            client: client(),
            database: database,
            repository: repository,
            fileStore: fileStore,
            space: space,
            dateSource: dateSource,
            backoff: { _ in }
        )
        _ = try await engine.enqueue(months: [thisMonth])
        _ = await engine.run(months: [thisMonth])
    }

    func testTheGridOnlyShowsWhatIsActuallyOnTheDevice() async throws {
        try await downloadOneMonth(count: 6)
        // One file never came down.
        try await database.writer.write { db in
            try db.execute(sql: "UPDATE localCopy SET state = 'queued' WHERE assetId = '2026-09-03'")
        }

        let photos = try await repository.photos(in: [thisMonth], localOnly: true)

        XCTAssertEqual(photos.count, 5)
        XCTAssertFalse(photos.contains { $0.id == "2026-09-03" })
        XCTAssertTrue(photos.allSatisfy(\.isLocal))
    }

    func testBadgeStateComesStraightFromTheJoin() async throws {
        try await downloadOneMonth(count: 4, favouriteEvery: 4)
        try await database.writer.write { db in
            try Verdict(assetId: "2026-09-01", value: .favourite, decidedAt: self.now, push: .pending).insert(db)
            try Verdict(assetId: "2026-09-02", value: .favourite, decidedAt: self.now, push: .pushed).insert(db)
            try db.execute(sql: "UPDATE asset SET reviewedAt = ? WHERE id IN ('2026-09-00', '2026-09-01')", arguments: [self.now])
        }

        let photos = try await repository.photos(in: [thisMonth], localOnly: true)
        let byId = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })

        // A server favourite with no verdict: gold heart, no pending marker.
        XCTAssertTrue(byId["2026-09-00"]!.isFavourite)
        XCTAssertFalse(byId["2026-09-00"]!.isPendingFavourite)
        XCTAssertTrue(byId["2026-09-00"]!.isReviewed)

        // A fresh verdict: pending.
        XCTAssertTrue(byId["2026-09-01"]!.isFavourite)
        XCTAssertTrue(byId["2026-09-01"]!.isPendingFavourite)

        // A pushed verdict reads like a server favourite again.
        XCTAssertTrue(byId["2026-09-02"]!.isFavourite)
        XCTAssertFalse(byId["2026-09-02"]!.isPendingFavourite)

        XCTAssertFalse(byId["2026-09-03"]!.isFavourite)
        XCTAssertFalse(byId["2026-09-03"]!.isReviewed)
    }

    func testSectionHeaderCountsMatchTheScopeSummary() async throws {
        try await downloadOneMonth(count: 10, favouriteEvery: 5)
        try await database.writer.write { db in
            try db.execute(sql: "UPDATE asset SET reviewedAt = ? WHERE id < '2026-09-04'", arguments: [self.now])
        }

        let photos = try await repository.photos(in: [thisMonth], localOnly: true)
        let sections = GridGrouping.sections(from: photos, filter: .all)
        let summary = try await repository.scopeSummaries().first { $0.month == thisMonth.string }

        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(sections[0].totalCount, summary?.assetCount)
        XCTAssertEqual(sections[0].reviewedCount, summary?.reviewedCount)
        XCTAssertEqual(sections[0].favouriteCount, summary?.favouriteCount)
    }

    func testThreeThousandThumbnailsGroupQuickly() async throws {
        seedAssets(month: thisMonth, count: 1_500, previewBytes: nil, thumbnailBytes: nil)
        seedAssets(month: lastMonth, count: 1_500, previewBytes: nil, thumbnailBytes: nil)
        try await pick([thisMonth, lastMonth])
        let enumerator = Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        )
        _ = try await enumerator.enumerate(thisMonth)
        _ = try await enumerator.enumerate(lastMonth)
        try await database.writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO localCopy (assetId, state, attempts, failed, previewBytes, thumbnailBytes, updatedAt)
                    SELECT id, 'local', 0, 0, 40000, 6000, ? FROM asset
                    """,
                arguments: [self.now]
            )
        }

        let started = Date()
        let photos = try await repository.photos(in: [thisMonth, lastMonth], localOnly: true)
        let sections = GridGrouping.sections(from: photos, filter: .all)
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(photos.count, 3_000)
        XCTAssertEqual(sections.count, 2)
        XCTAssertEqual(sections.reduce(0) { $0 + $1.photos.count }, 3_000)
        XCTAssertLessThan(elapsed, 2.0, "reading and grouping 3000 rows took \(elapsed)s")
    }
}
