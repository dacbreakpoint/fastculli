import Foundation
import GRDB
import XCTest
@testable import FastCulli

/// The one seam. Every engine test gets: the in-process fake Immich server, real GRDB on a
/// temporary database, real files in a temporary directory, and a clock that does not move.
///
/// Teardown asserts the fake never saw a delete, trash, archive, upload or album request, so
/// safety invariant 1 is checked by every single engine test, not by one of them.
@MainActor
class EngineTestCase: XCTestCase {
    var server: FakeImmichServer!
    var database: AppDatabase!
    var fileStore: FileStore!
    var space: StubSpaceProvider!
    var dateSource: DateSource!
    var repository: Repository!
    var verdictBook: VerdictBook!
    var tempRoot: URL!

    /// A Thursday in the middle of September 2026, so "last N months" is stable.
    nonisolated static let fixedNow = ImmichDateFormat.read("2026-09-20T12:00:00.000Z")!

    nonisolated var now: Date { Self.fixedNow }
    nonisolated var thisMonth: MonthKey { MonthKey(year: 2026, month: 9) }
    nonisolated var lastMonth: MonthKey { MonthKey(year: 2026, month: 8) }

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("FastCulliTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        database = try AppDatabase.onDisk(at: tempRoot.appendingPathComponent("db.sqlite"))
        fileStore = FileStore(root: tempRoot.appendingPathComponent("Previews", isDirectory: true))
        try fileStore.prepare()
        space = StubSpaceProvider(freeBytes: 64_000_000_000, capacityBytes: 128_000_000_000)
        dateSource = .fixed(Self.fixedNow)
        repository = Repository(database: database, dateSource: dateSource)
        verdictBook = VerdictBook(database: database, dateSource: dateSource)
        server = FakeImmichServer()
    }

    override func tearDownWithError() throws {
        XCTAssertEqual(server.violations, [], "the app reached an endpoint it must never call")
        server.shutDown()
        server = nil
        database = nil
        try? FileManager.default.removeItem(at: tempRoot)
        try super.tearDownWithError()
    }

    // MARK: - Seeding helpers

    /// `count` stills spread evenly through `month`, ids `<month>-00`, `<month>-01`, … in
    /// taken-at order.
    @discardableResult
    func seedAssets(
        month: MonthKey,
        count: Int,
        favouriteEvery: Int? = nil,
        previewBytes: Int? = 40_000,
        thumbnailBytes: Int? = 6_000
    ) -> [FakeImmichServer.FakeAsset] {
        let span = month.endUTC.timeIntervalSince(month.startUTC)
        let step = span / Double(count + 1)
        let assets = (0..<count).map { index in
            FakeImmichServer.FakeAsset(
                id: "\(month.string)-\(String(format: "%02d", index))",
                fileCreatedAt: month.startUTC.addingTimeInterval(step * Double(index + 1)),
                isFavorite: favouriteEvery.map { index % $0 == 0 } ?? false,
                previewByteTarget: previewBytes,
                thumbnailByteTarget: thumbnailBytes
            )
        }
        server.seed(assets)
        return assets
    }

    /// Pick months the way Home does, so the Scopes the engines need exist.
    @discardableResult
    func pick(_ months: [MonthKey]) async throws -> [MonthKey] {
        try await MonthPlanner(database: database, dateSource: dateSource).pick(months)
    }

    /// Settings with the defaults a fresh install has, in throwaway defaults and a throwaway
    /// Keychain service, so nothing a test sets reaches the next one.
    func makeSettings() -> SettingsStore {
        SettingsStore(
            defaults: UserDefaults(suiteName: "FastCulliTests-\(UUID().uuidString)")!,
            keychain: Keychain(service: "com.dacbreakpoint.fastculli.tests.\(UUID().uuidString)")
        )
    }

    /// The whole app's wiring on top of the seam: the fake answers every client it makes, and
    /// the network is whatever the test says it is. Settings and the Keychain are throwaway.
    func makeEnvironment(network: TestNetworkStatus = TestNetworkStatus()) -> AppEnvironment {
        let settings = makeSettings()
        settings.serverURLText = server.baseURL.absoluteString
        return AppEnvironment(
            settings: settings,
            database: database,
            fileStore: fileStore,
            space: space,
            dateSource: dateSource,
            session: server.makeSession(),
            baseURLOverride: server.baseURL,
            apiKeyOverride: server.apiKey,
            network: network
        )
    }

    /// Wait for something that arrives on the main actor a hop or two later.
    func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: @escaping @MainActor () async -> Bool,
        _ message: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let met = await condition()
        XCTAssertTrue(met, message, file: file, line: line)
    }

    func client(previewsOverCellular: Bool = true) -> ImmichClient {
        server.makeClient(previewsOverCellular: previewsOverCellular)
    }

    /// Safety invariant 2, checked on the wire: no request may carry `isFavorite: false` for an id
    /// that does not hold a local `notFavourite` Verdict. Install this in any test that pushes.
    func guardAgainstUnjustifiedUnfavourites() {
        let database = database!
        server.checkFavoriteUpdates { ids, isFavorite in
            guard !isFavorite else { return }
            let justified = (try? database.writer.read { db in
                try Verdict
                    .filter(ids.contains(Column("assetId")))
                    .filter(Column("value") == VerdictValue.notFavourite.rawValue)
                    .fetchCount(db)
            }) ?? 0
            XCTAssertEqual(
                justified, ids.count,
                "a push carried isFavorite:false for an id with no notFavourite Verdict"
            )
        }
    }
}
