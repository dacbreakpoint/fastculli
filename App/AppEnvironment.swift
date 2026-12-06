import Foundation
import Observation
import SwiftUI

/// Everything the screens need, wired once at launch. Under `-FastCulliUITest` it wires the
/// in-process fake Immich server and a throwaway database instead, so the UI smoke tests drive
/// the real app through the same seam the engine tests use.
@MainActor
@Observable
final class AppEnvironment {
    let settings: SettingsStore
    let database: AppDatabase
    let fileStore: FileStore
    let space: any SpaceProvider
    let dateSource: DateSource
    let repository: Repository
    /// Every decision about a photo, from the viewer and the Grid alike.
    let verdictBook: VerdictBook
    let imageStore: ImageStore
    /// On-device Apple Photos library (`PhotoKitLibrary` on device, `FakeLocalPhotoLibrary` in tests).
    let localLibrary: any LocalPhotoLibrary
    /// Joins live `localLibrary` metadata with GRDB's `localPhotoState` & `localScope` tables.
    let localStore: LocalLibraryStore
    /// Caches and prefetches thumbnails & previews for Local mode.
    let localImageLoader: LocalPhotoImageLoader
    let reachability = Reachability()
    /// Whether the server itself answers; every client made here reports to it.
    let serverHealth = ServerHealth()
    /// The two above as one value, or a status a test sets. Everything that decides whether a
    /// job may run reads this, never the monitors.
    let network: any NetworkStatusSource
    /// Set in `init`; every push in the app goes through it.
    private(set) var pushCoordinator: PushCoordinator!
    /// Set in `init`; every job that walks months or moves previews goes through it.
    private(set) var syncCoordinator: SyncCoordinator!
    /// Pushes while the app is in the background; set in `init`, registered by the App.
    private(set) var backgroundPush: BackgroundPush!
    /// Keeps a download running after the app is left: `BackgroundDownload` on the device.
    let backgroundTime: any BackgroundTime

    private let session: URLSession
    private let baseURLOverride: URL?
    private let apiKeyOverride: String?

    #if DEBUG
    /// Held so the fake keeps answering for the life of the app in UI-test mode.
    private var fakeServer: FakeImmichServer?
    #endif

    init(
        settings: SettingsStore,
        database: AppDatabase,
        fileStore: FileStore,
        space: any SpaceProvider,
        dateSource: DateSource = .system,
        session: URLSession = .shared,
        baseURLOverride: URL? = nil,
        apiKeyOverride: String? = nil,
        network: (any NetworkStatusSource)? = nil,
        backgroundTime: (any BackgroundTime)? = nil,
        localLibrary: (any LocalPhotoLibrary)? = nil
    ) {
        self.settings = settings
        self.database = database
        self.fileStore = fileStore
        self.space = space
        self.dateSource = dateSource
        self.repository = Repository(database: database, dateSource: dateSource)
        self.verdictBook = VerdictBook(database: database, dateSource: dateSource)
        self.imageStore = ImageStore(fileStore: fileStore)
        let resolvedLocal = localLibrary ?? PhotoKitLibrary()
        self.localLibrary = resolvedLocal
        self.localStore = LocalLibraryStore(
            database: database,
            library: resolvedLocal,
            dateSource: dateSource,
            includeImmichReviewed: { settings.isSyncImmichReviewedEnabled }
        )
        self.localImageLoader = LocalPhotoImageLoader(library: resolvedLocal)
        self.session = session
        self.baseURLOverride = baseURLOverride
        self.apiKeyOverride = apiKeyOverride
        self.network = network ?? DeviceNetworkStatus(reachability: reachability, serverHealth: serverHealth)
        self.backgroundTime = backgroundTime ?? BackgroundDownload()
        self.pushCoordinator = PushCoordinator(environment: self)
        self.syncCoordinator = SyncCoordinator(dependencies: .init(environment: self))
        self.backgroundPush = BackgroundPush(environment: self)
        self.serverHealth.makeClient = { [weak self] in
            guard let self, self.isConfigured else { return nil }
            return try? self.makeClient()
        }
        self.serverHealth.hasNetwork = { [weak self] in self?.reachability.isOnline ?? true }
        self.serverHealth.isVPNActive = { [weak self] in self?.reachability.usesVPN ?? false }
        // Trigger: the server answers again after a spell of silence.
        self.serverHealth.onRegained = { [weak self] in
            Task { await self?.pushCoordinator.push(auto: true) }
        }
        // Trigger: the network came back. Ask the server first, so the banner follows suit.
        self.reachability.onRegained = { [weak self] in
            Task {
                await self?.serverHealth.check()
                await self?.pushCoordinator.push(auto: true)
            }
        }
        self.reachability.start()
    }

    /// Every client reports whether a server answered, so a download that cannot connect raises
    /// the connection banner and the first request that gets through takes it down again.
    private var healthObserver: @Sendable (ImmichClient.Outcome) -> Void {
        let health = serverHealth
        return { outcome in
            Task { @MainActor in health.note(outcome) }
        }
    }

    /// The real app: database and files in Application Support / Caches, the shared URLSession.
    static func live() -> AppEnvironment {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-FastCulliUITest") {
            return uiTesting()
        }
        #endif
        do {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            let dbURL = support.appendingPathComponent("fastculli.sqlite")
            let legacyURL = support.appendingPathComponent("fastcull.sqlite")
            if !FileManager.default.fileExists(atPath: dbURL.path),
               FileManager.default.fileExists(atPath: legacyURL.path) {
                for suffix in ["", "-wal", "-shm"] {
                    let src = support.appendingPathComponent("fastcull.sqlite" + suffix)
                    let dst = support.appendingPathComponent("fastculli.sqlite" + suffix)
                    if FileManager.default.fileExists(atPath: src.path) {
                        try? FileManager.default.moveItem(at: src, to: dst)
                    }
                }
            }
            let database = try AppDatabase.onDisk(at: dbURL)
            let fileStore = try FileStore.standard()
            let env = AppEnvironment(
                settings: SettingsStore(),
                database: database,
                fileStore: fileStore,
                space: DeviceSpaceProvider(url: fileStore.root),
                session: ImmichClient.makeLiveSession()
            )
            env.serverHealth.warmupRetryDelay = 1.5
            env.serverHealth.warmupRetryRequiresVPN = true
            return env
        } catch {
            // A database we cannot open is not something the user can fix; run in memory so the
            // settings screen still comes up and says what went wrong in the log.
            let database = try! AppDatabase.inMemory()
            let fileStore = FileStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("Previews"))
            try? fileStore.prepare()
            let env = AppEnvironment(
                settings: SettingsStore(),
                database: database,
                fileStore: fileStore,
                space: DeviceSpaceProvider(url: fileStore.root),
                session: ImmichClient.makeLiveSession()
            )
            env.serverHealth.warmupRetryDelay = 1.5
            env.serverHealth.warmupRetryRequiresVPN = true
            return env
        }
    }

    /// The automatic push triggers (foreground, reachability, Session end). A UI test that wants
    /// to look at a *pending* badge suppresses them with `-FastCulliNoAutoPush`; the manual button
    /// and the end card still work.
    var autoPushEnabled: Bool {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("-FastCulliNoAutoPush")
        #else
        true
        #endif
    }

    /// The automatic look for new photos when the app comes to the front. A UI test that drives
    /// counting and downloading by hand turns it off with `-FastCulliNoAutoSync` so the two do not
    /// race for the same engines.
    var autoSyncEnabled: Bool {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("-FastCulliNoAutoSync")
        #else
        true
        #endif
    }

    /// Tidying up after a push. A UI test that needs the previews to stay on the device turns it
    /// off with `-FastCulliNoAutoDiscard`; the "Discard" buttons still work.
    var autoDiscardEnabled: Bool {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("-FastCulliNoAutoDiscard")
        #else
        true
        #endif
    }

    /// Counting the months when Home appears. `-FastCulliNoAutoCount` keeps a database that was
    /// seeded with `-FastCulliSeedDatabase` as it is, instead of recounting it against the fake.
    var autoCountEnabled: Bool {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("-FastCulliNoAutoCount")
        #else
        true
        #endif
    }

    /// The first-run cover normally only appears when nothing is configured, which leaves the
    /// UI tests no way onto step 3: the fake server's address is a fresh UUID nobody can type.
    /// `-FastCulliOnboarding` raises the cover over a configured app instead.
    var forcesOnboarding: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-FastCulliOnboarding")
        #else
        false
        #endif
    }

    /// True when `makeClient()` will work — either the user configured it, or we are running
    /// against the in-process fake.
    var isConfigured: Bool {
        baseURLOverride != nil || settings.isConfigured
    }

    /// Launch directly on the Local tab in UI tests / simulator screenshots.
    var startsOnLocalTab: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-FastCulliLocalTab")
        #else
        false
        #endif
    }

    func imageLoader(for source: PhotoSource) -> any PhotoImageLoader {
        switch source {
        case .immich: return imageStore
        case .local: return localImageLoader
        }
    }

    func backend(for source: PhotoSource) -> any CullBackend {
        switch source {
        case .immich: return ImmichCullBackend(environment: self)
        case .local: return LocalCullBackend(store: localStore)
        }
    }

    func makeClient() throws -> ImmichClient {
        var client: ImmichClient
        if let baseURLOverride {
            client = ImmichClient(
                baseURL: baseURLOverride,
                apiKey: apiKeyOverride ?? "",
                session: session,
                previewsOverCellular: !settings.wifiOnly
            )
        } else {
            guard let key = settings.apiKey, !key.isEmpty, !settings.serverURLText.isEmpty else {
                throw ImmichError.notConfigured
            }
            client = ImmichClient(
                baseURL: try ImmichClient.normalize(serverURL: settings.serverURLText),
                apiKey: key,
                session: session,
                previewsOverCellular: !settings.wifiOnly
            )
        }
        client.observer = healthObserver
        return client
    }

    #if DEBUG
    static func uiTesting() -> AppEnvironment {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FastCulliUITest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // `-FastCulliSeedDatabase <path>` starts from a copy of that database instead of an empty
        // one: `Scripts/simshot.sh` hands it the one copied off the phone, so the simulator
        // shows Home with a real library's months, and nothing personal enters the repo.
        let databaseURL = root.appendingPathComponent("db.sqlite")
        if let seed = argumentValue(after: "-FastCulliSeedDatabase") {
            try? FileManager.default.copyItem(atPath: seed, toPath: databaseURL.path)
            let wal = seed + "-wal"
            if FileManager.default.fileExists(atPath: wal) {
                try? FileManager.default.copyItem(atPath: wal, toPath: databaseURL.path + "-wal")
            }
        }
        let database = try! AppDatabase.onDisk(at: databaseURL)
        let fileStore = FileStore(root: root.appendingPathComponent("Previews", isDirectory: true))
        try? fileStore.prepare()

        let server = FakeImmichServer(assets: FakeImmichServer.uiTestAssets())
        // `-FastCulliManyMonths` gives the fake five years of history, one photo a month, so a
        // UI test can see where the ribbon lands once hundreds of columns have arrived.
        if ProcessInfo.processInfo.arguments.contains("-FastCulliManyMonths") {
            server.seed(FakeImmichServer.uiTestHistory())
        }
        // `-FastCulliServerDown` is a server nobody can reach: every request fails the way a box
        // behind a VPN fails from outside, which is the only way to see the connection banner.
        if ProcessInfo.processInfo.arguments.contains("-FastCulliServerDown") {
            server.inject(.transportError, forPathContaining: "/api/")
        }
        // `-FastCulliSlowPreviews` makes every preview take three seconds, so a download can
        // be seen while it runs: the arriving bar, "Cull the 4 here", Pause.
        if ProcessInfo.processInfo.arguments.contains("-FastCulliSlowPreviews") {
            server.inject(.delay(3), forPathContaining: "/thumbnail")
        }
        // `-FastCulliOfflineAfter <seconds>` is the train entering the tunnel: the network status
        // is online at launch, so the months are counted, and goes offline after that long.
        var network: TestNetworkStatus?
        if let after = argumentValue(after: "-FastCulliOfflineAfter").flatMap(Double.init) {
            let status = TestNetworkStatus(.wifi)
            network = status
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(after))
                // In a tunnel nothing gets through either, so the run in flight stops the way it would.
                server.inject(.transportError, forPathContaining: "/api/")
                status.status = .offline
            }
        }
        let defaults = UserDefaults(suiteName: "FastCulliUITest-\(UUID().uuidString)")!
        // The Keychain outlives the app, so a fixed service would carry a key written by one UI
        // test into the next launch and make `-FastCulliUnconfigured` look configured. Throwaway,
        // like the database and the defaults.
        let settings = SettingsStore(
            defaults: defaults,
            keychain: Keychain(service: "com.dacbreakpoint.fastculli.uitest.\(UUID().uuidString)")
        )

        // `-FastCulliUnconfigured` leaves the app looking like a fresh install, which is the only
        // way to see the first-run screen from a UI test.
        let unconfigured = ProcessInfo.processInfo.arguments.contains("-FastCulliUnconfigured")
        if !unconfigured {
            settings.serverURLText = server.baseURL.absoluteString
            settings.hasCompletedOnboarding = true
            settings.immichTabEnabled = true
        }

        let localStatus: LocalAuthorizationStatus = {
            if ProcessInfo.processInfo.arguments.contains("-FastCulliLocalNotDetermined") { return .notDetermined }
            if ProcessInfo.processInfo.arguments.contains("-FastCulliLocalDenied") { return .denied }
            return .authorized
        }()
        let localAssets = ProcessInfo.processInfo.arguments.contains("-FastCulliLocalEmpty")
            ? []
            : FakeLocalPhotoLibrary.uiTestAssets()
        let fakeLocal = FakeLocalPhotoLibrary(status: localStatus, assets: localAssets)

        let environment = AppEnvironment(
            settings: settings,
            database: database,
            fileStore: fileStore,
            space: StubSpaceProvider(freeBytes: 64_000_000_000, capacityBytes: 128_000_000_000),
            session: server.makeSession(),
            baseURLOverride: unconfigured ? nil : server.baseURL,
            apiKeyOverride: unconfigured ? nil : server.apiKey,
            network: network,
            localLibrary: fakeLocal
        )
        environment.fakeServer = server
        return environment
    }
    #endif
}

#if DEBUG
/// The word after a launch flag: `-FastCulliSeedDatabase /path` gives "/path".
private func argumentValue(after flag: String) -> String? {
    let arguments = ProcessInfo.processInfo.arguments
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

extension FakeImmichServer {
    /// Sixty months before this one, a single still in each except a stretch of thirty-nine
    /// empty ones in the middle, for the ribbon's scroll position and its folded gap.
    static func uiTestHistory(now: Date = Date()) -> [FakeAsset] {
        let month = MonthKey(localOf: now, calendar: .current)
        return (1...60).filter { $0 <= 10 || $0 >= 50 }.map { back in
            let old = month.advanced(byMonths: -back)
            return FakeAsset(
                id: "old-\(old.string)",
                fileCreatedAt: old.startUTC.addingTimeInterval(3600),
                previewByteTarget: 40_000,
                thumbnailByteTarget: 6_000
            )
        }
    }

    /// A small, stable library for the UI smoke tests: this month, twelve stills, three of them
    /// already favourites on the server.
    static func uiTestAssets(now: Date = Date()) -> [FakeAsset] {
        let month = MonthKey(localOf: now, calendar: .current)
        return (0..<12).map { index in
            var asset = FakeAsset(
                id: String(format: "ui-%02d", index),
                fileCreatedAt: month.startUTC.addingTimeInterval(Double(index) * 3600 + 3600),
                isFavorite: index % 4 == 3,
                previewByteTarget: 40_000,
                thumbnailByteTarget: 6_000
            )
            asset.originalFileName = String(format: "IMG_%04d.JPG", 8100 + index)
            asset.exif = FakeExif()
            return asset
        }
    }
}
#endif
