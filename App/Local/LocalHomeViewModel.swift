import Foundation
import Observation
import SwiftUI

/// What the Local tab's Home shows: Apple Photos permission state, the month ribbon built from
/// on-device still images, pending heart changes waiting to save in one batch, and photos marked
/// for deletion waiting in the review bin.
@MainActor
@Observable
final class LocalHomeViewModel {
    let environment: AppEnvironment

    private(set) var snapshot: LocalLibrarySnapshot = .empty
    private(set) var ribbon: RibbonModel
    private(set) var selectedMonth: MonthKey
    private(set) var hasLoaded = false
    private(set) var applyingHearts = false
    private(set) var deletingPhotos = false
    private(set) var notice: String?
    private(set) var errorMessage: String?

    private var selectedByUser = false
    private var changeObserverToken: AnyObject?
    private var refreshing = false
    private var refreshWanted = false

    init(environment: AppEnvironment) {
        self.environment = environment
        let today = environment.dateSource.currentMonth
        self.selectedMonth = today
        self.ribbon = RibbonModel(today: today, summaries: [], counts: [])
        self.changeObserverToken = environment.localLibrary.observeChanges { [weak self] in
            Task { @MainActor in
                await self?.refresh()
            }
        }
    }

    var today: MonthKey { environment.dateSource.currentMonth }

    /// Before the first read the snapshot is a blank one that says "not asked yet", which drew the
    /// permission card for a moment on every launch. PhotoKit answers this one at once, so ask it.
    var authorization: LocalAuthorizationStatus {
        hasLoaded ? snapshot.authorization : environment.localLibrary.authorizationStatus()
    }

    var eyebrow: String {
        guard authorization.canReadPhotos else { return "Photos on this \(DeviceWord.current)" }
        if !hasLoaded { return "Reading your library…" }
        guard snapshot.totalPhotos > 0 else { return "No photos yet" }
        return "\(Plural.photos(snapshot.totalPhotos)) · \(Plural.hearts(snapshot.totalHearts))"
    }

    var eyebrowParts: (lead: String, accent: String?) {
        guard authorization.canReadPhotos, hasLoaded, snapshot.totalPhotos > 0 else {
            return (eyebrow, nil)
        }
        return ("\(Plural.photos(snapshot.totalPhotos)) · ", Plural.hearts(snapshot.totalHearts))
    }

    func summary(for month: MonthKey) -> LocalMonthSummary? {
        snapshot.months.first { $0.month == month }
    }

    func select(_ month: MonthKey) {
        selectedMonth = month
        selectedByUser = true
    }

    // MARK: - Lifecycle & Refresh

    func appear() async {
        await refresh()
    }

    func requestAuthorization() async {
        _ = await environment.localLibrary.requestAuthorization()
        await refresh()
    }

    func refresh() async {
        if refreshing {
            refreshWanted = true
            return
        }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshWanted = false
            await readLibrary()
        } while refreshWanted
    }

    private func readLibrary() async {
        defer { hasLoaded = true }
        do {
            let fetched = try await environment.localStore.snapshot()
            snapshot = fetched
            let scopeSummaries = fetched.months.map { $0.asScopeSummary() }
            ribbon = RibbonModel(today: today, summaries: scopeSummaries, counts: [])
            if !selectedByUser || ribbon.column(for: selectedMonth) == nil {
                selectedMonth = defaultSelection(from: fetched.months)
                selectedByUser = false
            }
        } catch {
            errorMessage = describe(error)
        }
    }

    private func defaultSelection(from months: [LocalMonthSummary]) -> MonthKey {
        if let open = months.first(where: { $0.unreviewedCount > 0 || $0.pendingFavoriteCount > 0 || $0.flaggedForDeletionCount > 0 }) {
            return open.month
        }
        return months.first?.month ?? today
    }

    // MARK: - Actions

    func applyPendingFavorites() async {
        guard !applyingHearts, snapshot.pendingFavoriteCount > 0 else { return }
        applyingHearts = true
        errorMessage = nil
        notice = nil
        defer { applyingHearts = false }
        do {
            // Capture IDs that are about to become favourites so we can optionally mirror them to Immich.
            let newlyHeartedIds = try await environment.localStore.pendingPositiveFavoriteIds()
            let applied = try await environment.localStore.applyPendingFavorites()
            await refresh()
            var message = applied > 0 ? "Saved \(Plural.changes(applied)) to Apple Photos." : nil

            if !newlyHeartedIds.isEmpty,
               environment.isConfigured,
               environment.settings.heartSyncDirection.includesPhotosToImmich,
               let client = try? environment.makeClient() {
                let idSet = Set(newlyHeartedIds)
                let localMatches = snapshot.assets.filter { idSet.contains($0.id) && $0.isFavorite }
                if !localMatches.isEmpty {
                    let engine = HeartSyncEngine(
                        client: client,
                        library: environment.localLibrary,
                        database: environment.database
                    )
                    if let mirrored = try? await engine.mirrorLocalFavoritesToImmich(localAssets: localMatches),
                       mirrored > 0 {
                        message = "Saved \(Plural.changes(applied)) to Apple Photos and hearted \(mirrored) on Immich."
                    }
                }
            }
            notice = message
        } catch {
            errorMessage = describe(error)
        }
    }

    /// Deletes every photo marked for deletion, or only `ids` when a few were selected.
    @discardableResult
    func deleteAllFlagged(ids: [String]? = nil) async -> Int {
        guard !deletingPhotos, !snapshot.flaggedForDeletion.isEmpty else { return 0 }
        deletingPhotos = true
        errorMessage = nil
        notice = nil
        defer { deletingPhotos = false }
        do {
            let deleted = try await environment.localStore.deleteFlaggedAssets(ids: ids)
            await refresh()
            if deleted > 0 {
                notice = "Moved \(Plural.photos(deleted)) to Recently Deleted."
            }
            return deleted
        } catch {
            errorMessage = describe(error)
            return 0
        }
    }

    func unflagForDeletion(_ id: String) async {
        do {
            try await environment.localStore.setFlaggedForDeletion(false, for: id)
            await refresh()
        } catch {
            errorMessage = describe(error)
        }
    }

    /// Marks or unmarks several photos at once, for a selection.
    func setFlaggedForDeletion(_ flagged: Bool, ids: some Collection<String>) async {
        do {
            for id in ids {
                try await environment.localStore.setFlaggedForDeletion(flagged, for: id)
            }
            await refresh()
        } catch {
            errorMessage = describe(error)
        }
    }

    func clearAllDeletionFlags() async {
        do {
            try await environment.localStore.clearAllDeletionFlags()
            await refresh()
            notice = "Kept all marked photos."
        } catch {
            errorMessage = describe(error)
        }
    }

    func markDone(_ month: MonthKey) async {
        do {
            try await environment.localStore.markDone(month)
            await refresh()
        } catch {
            errorMessage = describe(error)
        }
    }

    func reopen(_ month: MonthKey) async {
        do {
            try await environment.localStore.reopen(month)
            await refresh()
        } catch {
            errorMessage = describe(error)
        }
    }

    private func describe(_ error: any Error) -> String {
        (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
