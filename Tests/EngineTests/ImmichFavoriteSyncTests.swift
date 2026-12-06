import GRDB
import XCTest
@testable import FastCulli

/// Tests for the additive `Immich ♥ → Apple Photos ♥` matcher and sync engine against
/// `FakeImmichServer`, `FakeLocalPhotoLibrary`, and a real GRDB database.
final class ImmichFavoriteSyncTests: XCTestCase {

    private var server: FakeImmichServer!
    private var database: AppDatabase!
    private let baseDate = Date(timeIntervalSince1970: 1_788_500_000) // September 2026

    override func setUp() async throws {
        try await super.setUp()
        database = try AppDatabase.inMemory()
    }

    override func tearDown() async throws {
        server?.shutDown()
        server = nil
        try await super.tearDown()
    }

    func testMatchesByDeviceIdThenMetadataFallbackAndSkipsNonDeviceAndAmbiguous() async throws {
        let month = MonthKey(localOf: baseDate, calendar: .current)
        let t0 = baseDate
        let t1 = baseDate.addingTimeInterval(600)
        let t2 = baseDate.addingTimeInterval(1200)
        let tBurst = baseDate.addingTimeInterval(2400)
        let tRemoteOnly = baseDate.addingTimeInterval(3600)

        let localAssets = [
            // 1. Exact deviceAssetId match (not hearted yet)
            LocalAssetMetadata(id: "PH-EXACT-1", month: month, creationDate: t0, localDateTime: t0, width: 4032, height: 3024, isFavorite: false),
            // 2. Metadata match (different deviceId, +1s drift, orientation swapped 3024x4032 vs 4032x3024, not hearted)
            LocalAssetMetadata(id: "PH-ICLOUD-2", month: month, creationDate: t1.addingTimeInterval(1.0), localDateTime: t1, width: 3024, height: 4032, isFavorite: false),
            // 3. Already hearted in Apple Photos
            LocalAssetMetadata(id: "PH-ALREADY-3", month: month, creationDate: t2, localDateTime: t2, width: 4032, height: 3024, isFavorite: true),
            // 4. Two burst photos at the same second with same dimensions
            LocalAssetMetadata(id: "PH-BURST-A", month: month, creationDate: tBurst, localDateTime: tBurst, width: 4032, height: 3024, isFavorite: false),
            LocalAssetMetadata(id: "PH-BURST-B", month: month, creationDate: tBurst.addingTimeInterval(0.4), localDateTime: tBurst, width: 4032, height: 3024, isFavorite: false),
            // 5. Local-only favourite that is NOT hearted on Immich (must NEVER be un-hearted!)
            LocalAssetMetadata(id: "PH-LOCAL-FAV", month: month, creationDate: tRemoteOnly.addingTimeInterval(900), localDateTime: tRemoteOnly, width: 4032, height: 3024, isFavorite: true),
        ]

        server = FakeImmichServer(assets: [
            FakeImmichServer.FakeAsset(id: "im-1", fileCreatedAt: t0, width: 4032, height: 3024, isFavorite: true, deviceAssetId: "PH-EXACT-1"),
            FakeImmichServer.FakeAsset(id: "im-2", fileCreatedAt: t1, width: 4032, height: 3024, isFavorite: true, deviceAssetId: "OLD-PHONE-ID"),
            FakeImmichServer.FakeAsset(id: "im-3", fileCreatedAt: t2, width: 4032, height: 3024, isFavorite: true, deviceAssetId: "PH-ALREADY-3"),
            // Burst tie resolved by filename (FakeLocalPhotoLibrary formats filename from last 4 chars of id -> "ST-A")
            FakeImmichServer.FakeAsset(id: "im-burst-ok", fileCreatedAt: tBurst, width: 4032, height: 3024, isFavorite: true, originalFileName: "IMG_ST-A.JPG"),
            // Burst tie with no matching filename -> skipped safely as ambiguous
            FakeImmichServer.FakeAsset(id: "im-burst-ambig", fileCreatedAt: tBurst, width: 4032, height: 3024, isFavorite: true, originalFileName: "OTHER.HEIC"),
            // Remote-only favourite (not on this iPhone)
            FakeImmichServer.FakeAsset(id: "im-remote-only", fileCreatedAt: tRemoteOnly, width: 6000, height: 4000, isFavorite: true),
            // Non-favourite on Immich (must be ignored)
            FakeImmichServer.FakeAsset(id: "im-not-fav", fileCreatedAt: tRemoteOnly.addingTimeInterval(900), width: 4032, height: 3024, isFavorite: false, deviceAssetId: "PH-LOCAL-FAV"),
        ])

        let library = FakeLocalPhotoLibrary(status: .authorized, assets: localAssets)
        let sync = ImmichToLocalFavoriteSync(client: server.makeClient(), library: library, database: database)

        let plan = try await sync.scan()
        XCTAssertEqual(plan.totalImmichFavorites, 6)
        XCTAssertEqual(Set(plan.toHeart.map(\.id)), ["PH-EXACT-1", "PH-ICLOUD-2", "PH-BURST-A"])
        XCTAssertEqual(plan.alreadyHeartedCount, 1)
        XCTAssertEqual(plan.notOnDeviceCount, 1)
        XCTAssertEqual(plan.ambiguousCount, 1)
        XCTAssertTrue(server.violations.isEmpty, "structured isFavorite filter must not trip fake server rules")

        // Apply in one strictly additive batch.
        let applied = try await sync.apply(plan)
        XCTAssertEqual(applied, 3)
        XCTAssertEqual(library.favoriteBatches.count, 1)
        XCTAssertEqual(library.favoriteBatches[0].setTrue, ["PH-BURST-A", "PH-EXACT-1", "PH-ICLOUD-2"])
        XCTAssertTrue(library.favoriteBatches[0].setFalse.isEmpty, "sync must be strictly additive")

        // Existing Apple Photos favourite not on Immich stays hearted!
        XCTAssertTrue(library.currentAssets.first { $0.id == "PH-LOCAL-FAV" }?.isFavorite == true)

        // Running scan again is idempotent: 0 left to heart.
        let rescan = try await sync.scan()
        XCTAssertTrue(rescan.toHeart.isEmpty)
        XCTAssertEqual(rescan.alreadyHeartedCount, 4)
    }

    func testScanRespectsMonthScope() async throws {
        let sep = MonthKey(year: 2026, month: 9)
        let aug = MonthKey(year: 2026, month: 8)
        let sepDate = sep.startUTC.addingTimeInterval(3600)
        let augDate = aug.startUTC.addingTimeInterval(3600)

        server = FakeImmichServer(assets: [
            FakeImmichServer.FakeAsset(id: "im-sep", fileCreatedAt: sepDate, isFavorite: true, deviceAssetId: "PH-SEP"),
            FakeImmichServer.FakeAsset(id: "im-aug", fileCreatedAt: augDate, isFavorite: true, deviceAssetId: "PH-AUG"),
        ])
        let library = FakeLocalPhotoLibrary(status: .authorized, assets: [
            LocalAssetMetadata(id: "PH-SEP", month: sep, creationDate: sepDate, localDateTime: sepDate, width: 4032, height: 3024, isFavorite: false),
            LocalAssetMetadata(id: "PH-AUG", month: aug, creationDate: augDate, localDateTime: augDate, width: 4032, height: 3024, isFavorite: false),
        ])

        let sync = ImmichToLocalFavoriteSync(client: server.makeClient(), library: library, database: database)
        let sepPlan = try await sync.scan(month: sep)
        XCTAssertEqual(sepPlan.toHeart.map(\.id), ["PH-SEP"])
    }

    func testBiDirectionalHeartSyncIsStrictlyAdditiveAndRespectsScope() async throws {
        let nov = MonthKey(year: 2026, month: 11)
        let jul = MonthKey(year: 2026, month: 7) // outside last 3 months (Sep..Nov)
        let novDate1 = nov.startUTC.addingTimeInterval(3600)
        let novDate2 = nov.startUTC.addingTimeInterval(7200)
        let julDate = jul.startUTC.addingTimeInterval(3600)

        server = FakeImmichServer(assets: [
            // Hearted on Immich, not on phone -> should heart on phone
            FakeImmichServer.FakeAsset(id: "im-nov-1", fileCreatedAt: novDate1, isFavorite: true, deviceAssetId: "PH-NOV-1"),
            // Hearted on phone, not on Immich -> should heart on Immich
            FakeImmichServer.FakeAsset(id: "im-nov-2", fileCreatedAt: novDate2, isFavorite: false, deviceAssetId: "PH-NOV-2"),
            // Old July favourite -> excluded by `.lastThreeMonths`
            FakeImmichServer.FakeAsset(id: "im-jul-1", fileCreatedAt: julDate, isFavorite: true, deviceAssetId: "PH-JUL-1"),
        ])

        let localAssets = [
            LocalAssetMetadata(id: "PH-NOV-1", month: nov, creationDate: novDate1, localDateTime: novDate1, width: 4032, height: 3024, isFavorite: false),
            LocalAssetMetadata(id: "PH-NOV-2", month: nov, creationDate: novDate2, localDateTime: novDate2, width: 4032, height: 3024, isFavorite: true),
            LocalAssetMetadata(id: "PH-JUL-1", month: jul, creationDate: julDate, localDateTime: julDate, width: 4032, height: 3024, isFavorite: false),
        ]
        let library = FakeLocalPhotoLibrary(status: .authorized, assets: localAssets)
        let engine = HeartSyncEngine(client: server.makeClient(), library: library, database: database)

        let plan = try await engine.scan(
            direction: .bothWays,
            scope: .lastThreeMonths,
            today: nov,
            cachedLocalAssets: localAssets
        )

        XCTAssertEqual(plan.toHeartInPhotos.map(\.id), ["PH-NOV-1"])
        XCTAssertEqual(plan.toHeartOnImmich.map(\.immichAssetId), ["im-nov-2"])

        let applied = try await engine.apply(
            plan,
            selectedPhotoIds: Set(plan.toHeartInPhotos.map(\.id)),
            selectedImmichIds: Set(plan.toHeartOnImmich.map(\.immichAssetId))
        )
        XCTAssertEqual(applied.heartedInPhotos, 1)
        XCTAssertEqual(applied.heartedOnImmich, 1)

        // Verify Immich received strictly `isFavorite: true`, never `false`.
        XCTAssertEqual(server.favoriteCalls.count, 1)
        XCTAssertEqual(server.favoriteCalls[0].ids, ["im-nov-2"])
        XCTAssertTrue(server.favoriteCalls[0].isFavorite)
        // Verify Apple Photos received strictly `setTrue`, never `setFalse`.
        XCTAssertEqual(library.favoriteBatches.count, 1)
        XCTAssertEqual(library.favoriteBatches[0].setTrue, ["PH-NOV-1"])
        XCTAssertTrue(library.favoriteBatches[0].setFalse.isEmpty)
    }

    func testTimestampClusteringGroupsNearbyShotsAndClampsImmichRequests() async throws {
        let nov = MonthKey(year: 2026, month: 11)
        let t1 = nov.startUTC.addingTimeInterval(3600)          // cluster 1
        let t2 = t1.addingTimeInterval(120)                     // within 15 min -> merged into cluster 1
        let t3 = nov.startUTC.addingTimeInterval(86_400 * 5)    // 5 days later -> cluster 2

        let localAssets = [
            LocalAssetMetadata(id: "PH-1", month: nov, creationDate: t1, localDateTime: t1, width: 4032, height: 3024, isFavorite: true),
            LocalAssetMetadata(id: "PH-2", month: nov, creationDate: t2, localDateTime: t2, width: 4032, height: 3024, isFavorite: true),
            LocalAssetMetadata(id: "PH-3", month: nov, creationDate: t3, localDateTime: t3, width: 4032, height: 3024, isFavorite: true),
        ]

        let clusters = HeartSyncEngine.buildTimestampClusters(for: localAssets)
        XCTAssertEqual(clusters.count, 2, "shots 2 minutes apart merge into 1 cluster; shot 5 days later is cluster 2")

        // Seed Immich with unrelated distant photos + our 3 matches.
        let distant = MonthKey(year: 2020, month: 1).startUTC.addingTimeInterval(3600)
        server = FakeImmichServer(assets: [
            FakeImmichServer.FakeAsset(id: "im-old-noise", fileCreatedAt: distant, isFavorite: false),
            FakeImmichServer.FakeAsset(id: "im-1", fileCreatedAt: t1, isFavorite: false, deviceAssetId: "PH-1"),
            FakeImmichServer.FakeAsset(id: "im-2", fileCreatedAt: t2, isFavorite: false, deviceAssetId: "PH-2"),
            FakeImmichServer.FakeAsset(id: "im-3", fileCreatedAt: t3, isFavorite: false, deviceAssetId: "PH-3"),
        ])

        let library = FakeLocalPhotoLibrary(status: .authorized, assets: localAssets)
        let engine = HeartSyncEngine(client: server.makeClient(), library: library, database: database)
        let plan = try await engine.scan(
            direction: .photosToImmich,
            scope: .allTime,
            today: nov,
            cachedLocalAssets: localAssets
        )

        XCTAssertEqual(Set(plan.toHeartOnImmich.map(\.immichAssetId)), ["im-1", "im-2", "im-3"])
        // Exactly 2 tight cluster metadata queries, never a full-library scan.
        XCTAssertEqual(server.requests(matching: "/api/search/metadata").count, 2)
    }
}
