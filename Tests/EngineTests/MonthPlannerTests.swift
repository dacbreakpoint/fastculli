import XCTest
import GRDB
@testable import FastCulli

/// Picking months writes Scopes and nothing else. Real GRDB on a temp database, as every
/// engine test.
@MainActor
final class MonthPlannerTests: EngineTestCase {

    private func planner() -> MonthPlanner {
        MonthPlanner(database: database, dateSource: dateSource)
    }

    private let july = MonthKey(year: 2026, month: 7)
    private let june = MonthKey(year: 2026, month: 6)

    func testPickingMonthsWritesOneSelectedScopeEach() async throws {
        let added = try await planner().pick([thisMonth, lastMonth, july])

        XCTAssertEqual(added.map(\.string), ["2026-09", "2026-08", "2026-07"], "in the order they were asked for")
        let scopes = try await repository.scopes()
        XCTAssertEqual(scopes.map(\.month), ["2026-09", "2026-08", "2026-07"], "newest first from the repository")
        XCTAssertTrue(scopes.allSatisfy { $0.discardRequestedAt == nil && $0.discardingSince == nil })
        XCTAssertTrue(scopes.allSatisfy { $0.createdAt == now })
    }

    func testPickingAMonthTwiceChangesNothing() async throws {
        let august = lastMonth
        try await planner().pick([august])
        try await database.writer.write { db in
            if var scope = try Scope.fetchOne(db, key: august.string) {
                scope.cursorIndex = 7
                scope.serverCount = 42
                try scope.update(db)
            }
        }

        let added = try await planner().pick([august, july])

        XCTAssertEqual(added.map(\.string), ["2026-07"], "only the new month is added")
        let scope = try await repository.scope(august)
        XCTAssertEqual(scope?.cursorIndex, 7, "the month that was already picked is left exactly as it is")
        XCTAssertEqual(scope?.serverCount, 42)
        let scopes = try await repository.scopes()
        XCTAssertEqual(scopes.count, 2)
    }

    func testTheSameMonthTwiceInOnePickIsOneScope() async throws {
        let added = try await planner().pick([june, june])

        XCTAssertEqual(added.map(\.string), ["2026-06"])
        let scopes = try await repository.scopes()
        XCTAssertEqual(scopes.count, 1)
    }

    func testPickingNothingDoesNothing() async throws {
        let added = try await planner().pick([])

        XCTAssertEqual(added, [])
        let scopes = try await repository.scopes()
        XCTAssertEqual(scopes.count, 0)
    }

    func testTheCurrentMonthIsPickedOnItsOwnWhenItIsKeptFresh() async throws {
        let added = try await planner().ensureCurrentMonth(keepFresh: true)

        XCTAssertTrue(added)
        let scopes = try await repository.scopes()
        XCTAssertEqual(scopes.map(\.month), ["2026-09"])

        let again = try await planner().ensureCurrentMonth(keepFresh: true)
        XCTAssertFalse(again, "the second time there is nothing to add")
        let afterwards = try await repository.scopes()
        XCTAssertEqual(afterwards.count, 1)
    }

    func testKeepingThisMonthFreshTurnedOffPicksNothing() async throws {
        let added = try await planner().ensureCurrentMonth(keepFresh: false)

        XCTAssertFalse(added)
        let scopes = try await repository.scopes()
        XCTAssertEqual(scopes.count, 0)
    }

    func testAScopeSurvivesADiscardAndIsNeverNarrowedAway() async throws {
        seedAssets(month: lastMonth, count: 3)
        try await pick([lastMonth])
        _ = try await Enumerator(
            client: client(), database: database, repository: repository, dateSource: dateSource
        ).enumerate(lastMonth)
        let engine = DownloadEngine(
            client: client(),
            database: database,
            repository: repository,
            fileStore: fileStore,
            space: space,
            dateSource: dateSource,
            backoff: { _ in }
        )
        _ = try await engine.enqueue(months: [lastMonth])
        _ = await engine.run(months: [lastMonth])
        _ = try await DiscardEngine(
            database: database, repository: repository, fileStore: fileStore, dateSource: dateSource
        ).discard(lastMonth)

        // Picking every other month does not touch the discarded one: the planner never narrows.
        try await planner().pick([thisMonth, july])

        let scope = try await repository.scope(lastMonth)
        XCTAssertNotNil(scope, "the Scope is history and stays")
        XCTAssertNil(scope?.discardingSince)
        let assets = try await repository.assets(in: lastMonth)
        XCTAssertEqual(assets.count, 3)
    }
}
