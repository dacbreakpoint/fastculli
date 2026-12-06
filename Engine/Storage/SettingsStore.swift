import Foundation
import Observation
import os

/// A pluggable input scheme for the culling viewer.
enum CullingMethodKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case zones
    case rails

    var id: String { rawValue }

    var title: String {
        switch self {
        case .zones: return "Zones"
        case .rails: return "Rails"
        }
    }

    var blurb: String {
        switch self {
        case .zones: return "Tap the screen: the whole right half moves on, top-left turns the heart on or off, bottom-left goes back."
        case .rails: return "Buttons on both edges, photo in the middle. Big targets for two hands."
        }
    }
}

/// Light or dark for everything but the viewer, which is black either way. The engine knows only
/// the choice; the app turns it into a colour scheme.
enum AppearancePreference: String, Codable, Sendable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

/// Preferred direction when syncing hearts between Apple Photos and Immich.
/// Always additive: hearts are only ever added (`isFavorite = true`), never removed.
enum HeartSyncDirection: String, Codable, Sendable, CaseIterable, Identifiable {
    case off
    case immichToPhotos
    case bothWays
    case photosToImmich

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .off: return "Off"
        case .immichToPhotos: return "Immich → Phone"
        case .bothWays: return "Both ways"
        case .photosToImmich: return "Phone → Immich"
        }
    }

    var includesImmichToPhotos: Bool {
        self == .immichToPhotos || self == .bothWays
    }

    var includesPhotosToImmich: Bool {
        self == .photosToImmich || self == .bothWays
    }

    /// Active directions shown in the Sync Hearts sheet (excluding `.off`).
    static let activeCases: [HeartSyncDirection] = [.immichToPhotos, .bothWays, .photosToImmich]
}

/// Time range scanned by the Heart Sync sheet. Scoped by default so scans complete in ~1–2s.
enum HeartSyncScope: String, Codable, Sendable, CaseIterable, Identifiable {
    case thisMonth
    case lastThreeMonths
    case allTime

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .thisMonth: return "This month"
        case .lastThreeMonths: return "Last 3 mo"
        case .allTime: return "All time"
        }
    }

    /// Inclusive start date in UTC for Immich filtering (nil for `.allTime`).
    func startDate(relativeTo today: MonthKey) -> Date? {
        switch self {
        case .thisMonth:
            return today.startUTC
        case .lastThreeMonths:
            return today.advanced(byMonths: -2).startUTC
        case .allTime:
            return nil
        }
    }

    func includes(month: MonthKey, relativeTo today: MonthKey) -> Bool {
        switch self {
        case .thisMonth:
            return month == today
        case .lastThreeMonths:
            return month >= today.advanced(byMonths: -2)
        case .allTime:
            return true
        }
    }
}

/// Everything the user set, plus the API key in the Keychain. Values are written through on change.
@MainActor
@Observable
final class SettingsStore {
    private let defaults: UserDefaults
    private let keychain: Keychain

    var serverURLText: String { didSet { defaults.set(serverURLText, forKey: Key.serverURL) } }
    /// The current month is picked on its own, and new photos in it come down on their own.
    var keepCurrentMonthFresh: Bool {
        didSet { defaults.set(keepCurrentMonthFresh, forKey: Key.keepCurrentMonthFresh) }
    }
    /// After a push, a month that is fully looked at gives its previews back on its own.
    var autoDiscard: Bool { didSet { defaults.set(autoDiscard, forKey: Key.autoDiscard) } }
    var wifiOnly: Bool { didSet { defaults.set(wifiOnly, forKey: Key.wifiOnly) } }
    /// Look for new photos on the server whenever the app comes to the front, and download them.
    var autoSync: Bool { didSet { defaults.set(autoSync, forKey: Key.autoSync) } }
    /// When the last automatic look happened, so launching twice does not walk the months twice.
    var lastAutoSyncAt: Date? { didSet { defaults.set(lastAutoSyncAt, forKey: Key.lastAutoSyncAt) } }
    /// Draw the zone guide over the first photo of a Session until the first decision.
    var showZoneGuide: Bool { didSet { defaults.set(showZoneGuide, forKey: Key.showZoneGuide) } }
    var gridColumnsCompact: Int { didSet { defaults.set(gridColumnsCompact, forKey: Key.gridColumnsCompact) } }
    var gridColumnsRegular: Int { didSet { defaults.set(gridColumnsRegular, forKey: Key.gridColumnsRegular) } }
    var squareCells: Bool { didSet { defaults.set(squareCells, forKey: Key.squareCells) } }
    var mirrorZones: Bool { didSet { defaults.set(mirrorZones, forKey: Key.mirrorZones) } }
    var showVerdictTrail: Bool { didSet { defaults.set(showVerdictTrail, forKey: Key.showVerdictTrail) } }
    /// nil means "follow the size class"; set explicitly it overrides, per device.
    var cullingMethodOverride: CullingMethodKind? {
        didSet { defaults.set(cullingMethodOverride?.rawValue, forKey: Key.cullingMethod) }
    }

    /// Follow the system unless pinned to light or dark.
    var appearance: AppearancePreference {
        didSet { defaults.set(appearance.rawValue, forKey: Key.appearance) }
    }

    /// True once the user has completed or dismissed the first-run Welcome guide (either by
    /// choosing Local Photos, connecting Immich, or skipping). Prevents re-showing onboarding on
    /// relaunch for users who choose Local-only mode without an Immich server.
    var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Key.hasCompletedOnboarding) }
    }

    /// Whether the Immich tab and Immich settings are shown. True whenever Immich is configured or
    /// the user chose Immich; false when the user explicitly chose Local-only mode.
    var immichTabEnabled: Bool {
        didSet { defaults.set(immichTabEnabled, forKey: Key.immichTabEnabled) }
    }

    /// Preferred additive heart sync direction between Apple Photos and Immich.
    var heartSyncDirection: HeartSyncDirection {
        didSet { defaults.set(heartSyncDirection.rawValue, forKey: Key.heartSyncDirection) }
    }

    /// Default time range in the Heart Sync sheet.
    var heartSyncScope: HeartSyncScope {
        didSet { defaults.set(heartSyncScope.rawValue, forKey: Key.heartSyncScope) }
    }

    /// Optional (off by default): treat photos already reviewed in Immich as looked at in Local
    /// mode too. Kept off by default so users who still want to review those months in Local for
    /// deletion aren't skipped automatically.
    var syncImmichReviewedToLocal: Bool {
        didSet {
            defaults.set(syncImmichReviewedToLocal, forKey: Key.syncImmichReviewedToLocal)
            let value = syncImmichReviewedToLocal
            reviewedSyncFlag.withLock { $0 = value }
        }
    }

    private let reviewedSyncFlag: OSAllocatedUnfairLock<Bool>

    /// Thread-safe snapshot readable from background `LocalLibraryStore` reads without hopping to MainActor.
    nonisolated var isSyncImmichReviewedEnabled: Bool {
        reviewedSyncFlag.withLock { $0 }
    }

    private(set) var apiKey: String?

    var isConfigured: Bool {
        !serverURLText.isEmpty && !(apiKey ?? "").isEmpty
    }

    var maskedAPIKey: String? {
        apiKey.map(Keychain.mask)
    }

    init(defaults: UserDefaults = .standard, keychain: Keychain = Keychain()) {
        self.defaults = defaults
        self.keychain = keychain
        self.serverURLText = defaults.string(forKey: Key.serverURL) ?? ""
        self.keepCurrentMonthFresh = defaults.object(forKey: Key.keepCurrentMonthFresh) as? Bool ?? true
        self.autoDiscard = defaults.object(forKey: Key.autoDiscard) as? Bool ?? true
        self.wifiOnly = defaults.object(forKey: Key.wifiOnly) as? Bool ?? true
        self.autoSync = defaults.object(forKey: Key.autoSync) as? Bool ?? true
        self.lastAutoSyncAt = defaults.object(forKey: Key.lastAutoSyncAt) as? Date
        self.showZoneGuide = defaults.object(forKey: Key.showZoneGuide) as? Bool ?? true
        self.gridColumnsCompact = defaults.object(forKey: Key.gridColumnsCompact) as? Int ?? 4
        self.gridColumnsRegular = defaults.object(forKey: Key.gridColumnsRegular) as? Int ?? 6
        self.squareCells = defaults.object(forKey: Key.squareCells) as? Bool ?? true
        self.mirrorZones = defaults.object(forKey: Key.mirrorZones) as? Bool ?? false
        self.showVerdictTrail = defaults.object(forKey: Key.showVerdictTrail) as? Bool ?? true
        self.cullingMethodOverride = (defaults.string(forKey: Key.cullingMethod)).flatMap(CullingMethodKind.init)
        self.appearance = defaults.string(forKey: Key.appearance).flatMap(AppearancePreference.init) ?? .system
        let storedKey = keychain.get(account: Key.apiKeyAccount)
        self.apiKey = storedKey
        let configured = !(defaults.string(forKey: Key.serverURL) ?? "").isEmpty && !(storedKey ?? "").isEmpty
        self.hasCompletedOnboarding = defaults.object(forKey: Key.hasCompletedOnboarding) as? Bool ?? configured
        self.immichTabEnabled = defaults.object(forKey: Key.immichTabEnabled) as? Bool ?? configured
        self.heartSyncDirection = defaults.string(forKey: Key.heartSyncDirection).flatMap(HeartSyncDirection.init) ?? .immichToPhotos
        self.heartSyncScope = defaults.string(forKey: Key.heartSyncScope).flatMap(HeartSyncScope.init) ?? .lastThreeMonths
        let reviewedSync = defaults.object(forKey: Key.syncImmichReviewedToLocal) as? Bool ?? false
        self.syncImmichReviewedToLocal = reviewedSync
        self.reviewedSyncFlag = OSAllocatedUnfairLock(initialState: reviewedSync)
    }

    func setAPIKey(_ key: String?) {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        keychain.set(trimmed, account: Key.apiKeyAccount)
        apiKey = (trimmed?.isEmpty ?? true) ? nil : trimmed
        if apiKey != nil {
            immichTabEnabled = true
        }
    }

    /// The permissions the API key needs, shown on the settings screen.
    static let requiredPermissions = ["asset.read", "asset.view", "asset.update", "asset.statistics"]

    private enum Key {
        static let serverURL = "serverURL"
        static let keepCurrentMonthFresh = "keepCurrentMonthFresh"
        static let autoDiscard = "autoDiscard"
        static let wifiOnly = "wifiOnly"
        static let autoSync = "autoSync"
        static let lastAutoSyncAt = "lastAutoSyncAt"
        static let showZoneGuide = "showZoneGuide"
        static let gridColumnsCompact = "gridColumnsCompact"
        static let gridColumnsRegular = "gridColumnsRegular"
        static let squareCells = "squareCells"
        static let mirrorZones = "mirrorZones"
        static let showVerdictTrail = "showVerdictTrail"
        static let cullingMethod = "cullingMethod"
        static let appearance = "appearance"
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let immichTabEnabled = "immichTabEnabled"
        static let heartSyncDirection = "heartSyncDirection"
        static let heartSyncScope = "heartSyncScope"
        static let syncImmichReviewedToLocal = "syncImmichReviewedToLocal"
        static let apiKeyAccount = "apiKey"
    }
}
