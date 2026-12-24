import Foundation
import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The Grid's words for the three filters. The engine's own `title` stays as it is, because the
/// screen speaks the glossary and the engine speaks its enum.
extension GridFilter {
    var screenTitle: String {
        switch self {
        case .all: return "All"
        case .unreviewed: return "Not looked at"
        case .favourites: return "Hearts"
        case .passed: return "Passed"
        case .toDelete: return "To delete"
        }
    }

    var pillSymbol: String? {
        switch self {
        case .all: return nil
        case .unreviewed: return "circle.dashed"
        case .favourites: return "heart.fill"
        case .passed: return "checkmark"
        case .toDelete: return "trash"
        }
    }
}

/// One month of thumbnails: the previews that month has on this device (or in Apple Photos for
/// Local mode), grouped into days by the active filter, plus the neighbouring months the mini
/// ribbon hops between.
///
/// The counts on the capsule and in the sentence are of the whole month, never of the slice on
/// screen, so switching the filter never looks like photos disappeared.
@MainActor
@Observable
final class GridViewModel {
    let environment: AppEnvironment
    let source: PhotoSource

    /// The month on screen. The mini ribbon changes it without leaving the Grid.
    private(set) var month: MonthKey
    private(set) var days: [DaySection] = []
    private(set) var summary: ScopeSummary?
    /// The months the mini ribbon draws.
    private(set) var ribbon: [RibbonColumn] = []
    private(set) var loading = false
    /// The first read has answered: the Grid draws thumbnails or its empty state, not a skeleton.
    private(set) var hasLoaded = false

    /// Multi-select mode for bulk share / heart / mark-for-deletion.
    private(set) var isSelecting = false
    private(set) var selectedIds: Set<String> = []
    private(set) var applyingBulkAction = false

    var filter: GridFilter = .all {
        didSet {
            if oldValue != filter {
                regroup()
                pruneSelection()
            }
        }
    }

    var availableFilters: [GridFilter] {
        GridFilter.filters(for: source)
    }

    /// Every local photo of the month, unfiltered.
    private var photos: [PhotoRow] = []
    /// Photos of the month still on their way (Immich only).
    private(set) var arriving: [PhotoRow] = []
    /// Set when the screen was pushed without a month, so the newest month with previews stands in.
    private var pickNewestLocalMonth: Bool

    init(environment: AppEnvironment, month: MonthKey?, source: PhotoSource = .immich) {
        self.environment = environment
        self.source = source
        self.month = month ?? MonthKey(utcOf: environment.dateSource.now())
        self.pickNewestLocalMonth = month == nil
    }

    // MARK: - Derived

    /// Nothing of this month is on the device or on its way, so there is nothing to draw and
    /// something to offer.
    var isEmpty: Bool { photos.isEmpty && arriving.isEmpty }

    /// The flat, ordered list the viewer walks: exactly what the Grid draws, filter and all,
    /// without the squares still on their way.
    var order: [PhotoRow] { days.flatMap(\.photos).filter(\.isLocal) }

    /// Currently selected photos, preserving chronological Grid order.
    var selectedPhotos: [PhotoRow] {
        guard !selectedIds.isEmpty else { return [] }
        return order.filter { selectedIds.contains($0.id) }
    }

    var selectedCount: Int { selectedPhotos.count }

    var allVisibleSelected: Bool {
        let visible = order
        return !visible.isEmpty && visible.allSatisfy { selectedIds.contains($0.id) }
    }

    /// True when at least one photo is selected and every selected photo is already hearted.
    var allSelectedAreFavourites: Bool {
        let selected = selectedPhotos
        return !selected.isEmpty && selected.allSatisfy(\.isFavourite)
    }

    /// True when at least one photo is selected and every selected photo is already marked for deletion.
    var allSelectedAreFlaggedForDeletion: Bool {
        let selected = selectedPhotos
        return !selected.isEmpty && selected.allSatisfy(\.flaggedForDeletion)
    }

    /// "340 photos · 120 looked at · 41 hearts", and while the month comes down a second line
    /// that says how much of it is here.
    var sentence: String {
        let total = summary?.assetCount ?? photos.count
        let reviewed = summary?.reviewedCount ?? photos.count(where: \.isReviewed)
        let hearted = summary?.favouriteCount ?? photos.count(where: \.isFavourite)
        let counts = "\(Plural.photos(total)) · \(reviewed) looked at · \(Plural.hearts(hearted))"
        if !arriving.isEmpty {
            return counts + "\n\(photos.count) of \(photos.count + arriving.count) here · dashed squares are still on their way"
        }
        if let summary, summary.isPartiallyLocal {
            let reviewable = max(summary.reviewableCount, photos.count)
            if summary.failedCount > 0 {
                return counts + "\n\(photos.count) of \(reviewable) here · \(Plural.previews(summary.failedCount)) failed to download"
            }
            let missing = max(0, reviewable - photos.count)
            return counts + "\n\(photos.count) of \(reviewable) here · \(missing) not downloaded yet"
        }
        return counts
    }

    /// While the month is still coming down: the photos that are here and not looked at, so
    /// culling can start on them before the rest arrives ("Cull the 88 here"). Empty once the
    /// month is complete, when the bottom bar's own verbs take over.
    var arrivedToCull: [PhotoRow] {
        arriving.isEmpty ? [] : GridGrouping.arrivedToCull(photos)
    }

    /// How many photos of the month a filter would show.
    func count(_ filter: GridFilter) -> Int {
        photos.count(where: filter.matches)
    }

    /// "Not looked at · 220" for the capsule. "All" carries no count, because it is the whole
    /// month and the sentence above already says how big that is.
    var capsuleTitle: String {
        filter == .all ? filter.screenTitle : "\(filter.screenTitle) · \(count(filter))"
    }

    func menuTitle(_ filter: GridFilter) -> String {
        "\(filter.screenTitle) · \(count(filter))"
    }

    // MARK: - Actions

    func show(_ month: MonthKey) {
        guard month != self.month else { return }
        exitSelectionMode()
        self.month = month
        Task { await reload() }
    }

    // MARK: - Selection

    func enterSelectionMode(selecting photoId: String? = nil) {
        isSelecting = true
        selectedIds.removeAll()
        if let photoId {
            selectedIds.insert(photoId)
        }
    }

    func exitSelectionMode() {
        isSelecting = false
        selectedIds.removeAll()
    }

    func toggleSelection(_ photoId: String) {
        if selectedIds.contains(photoId) {
            selectedIds.remove(photoId)
        } else {
            selectedIds.insert(photoId)
        }
    }

    // MARK: Long-press and slide

    private var dragSelection: DragSelection?

    /// The finger stayed down on a thumbnail: selection starts there, without Select first.
    func beginDragSelection(at photoId: String) {
        if !isSelecting {
            isSelecting = true
            selectedIds.removeAll()
        }
        let drag = DragSelection(anchorId: photoId, order: order.map(\.id), selected: selectedIds)
        dragSelection = drag
        selectedIds = drag.selection(over: photoId, order: order.map(\.id))
    }

    /// The finger slid over another thumbnail, or off the grid (nil keeps the last range).
    func extendDragSelection(over photoId: String?) {
        guard let dragSelection, let photoId else { return }
        let next = dragSelection.selection(over: photoId, order: order.map(\.id))
        if next != selectedIds { selectedIds = next }
    }

    func endDragSelection() {
        dragSelection = nil
    }

    func toggleSelectAllVisible() {
        let visible = order
        guard !visible.isEmpty else { return }
        if allVisibleSelected {
            selectedIds.removeAll()
        } else {
            selectedIds = Set(visible.map(\.id))
        }
    }

    private func pruneSelection() {
        guard !selectedIds.isEmpty else { return }
        let visible = Set(order.map(\.id))
        selectedIds.formIntersection(visible)
    }

    func reload() async {
        loading = true
        defer {
            loading = false
            hasLoaded = true
        }
        do {
            switch source {
            case .immich:
                let summaries = try await environment.repository.scopeSummaries()
                if pickNewestLocalMonth {
                    pickNewestLocalMonth = false
                    if let newest = summaries.filter({ $0.localCount > 0 }).map(\.key).max() {
                        month = newest
                    }
                }
                summary = summaries.first { $0.key == month }
                let all = try await environment.repository.photos(in: [month])
                photos = all.filter(\.isLocal)
                arriving = all.filter(\.isOnItsWay)
                ribbon = Self.miniColumns(today: today, summaries: summaries, showing: month)
                regroup()
                pruneSelection()
            case .local:
                let snap = try await environment.localStore.snapshot()
                let summaries = snap.months.map { $0.asScopeSummary() }
                if pickNewestLocalMonth {
                    pickNewestLocalMonth = false
                    if let newest = summaries.map(\.key).max() {
                        month = newest
                    }
                }
                summary = summaries.first { $0.key == month }
                photos = await environment.localStore.photos(in: month)
                arriving = []
                ribbon = Self.miniColumns(today: today, summaries: summaries, showing: month)
                regroup()
                pruneSelection()
            }
        } catch {
            photos = []
            arriving = []
            days = []
        }
    }

    /// The Grid's heart, on the same table as the viewer's: a decision you already made is taken
    /// back, the origin library's own flag is turned over.
    func toggleFavourite(_ photo: PhotoRow) async {
        guard let index = photos.firstIndex(where: { $0.id == photo.id }) else { return }
        let backend = environment.backend(for: source)
        let value: VerdictValue?
        do {
            value = try await backend.toggleFavourite(for: photo.id)
        } catch {
            return
        }
        photos[index].flaggedForDeletion = false
        photos[index].verdictValue = value
        photos[index].verdictPush = value == nil ? nil : .pending
        regroup()
        await refreshSummaryOnly()
        if source == .immich {
            schedulePush()
        }
    }

    /// Local mode only: toggle whether a photo is marked for deletion right from the Grid.
    func toggleFlagForDeletion(_ photo: PhotoRow) async {
        guard source.allowsDeletion,
              let index = photos.firstIndex(where: { $0.id == photo.id }) else { return }
        let next = !photos[index].flaggedForDeletion
        do {
            try await environment.localStore.setFlaggedForDeletion(next, for: photo.id)
        } catch {
            return
        }
        photos[index].flaggedForDeletion = next
        if next {
            if photos[index].reviewedAt == nil {
                photos[index].reviewedAt = environment.dateSource.now()
            }
            if photos[index].verdictValue == .favourite {
                photos[index].verdictValue = nil
                photos[index].verdictPush = nil
            }
        }
        regroup()
        await refreshSummaryOnly()
    }

    /// Bulk-heart or bulk-unheart the currently selected photos, changing only photos whose
    /// current favourite state differs from `wantFavourite`.
    func bulkSetFavourite(_ wantFavourite: Bool) async {
        let targets = selectedPhotos.filter { $0.isFavourite != wantFavourite }
        guard !targets.isEmpty, !applyingBulkAction else {
            exitSelectionMode()
            return
        }
        applyingBulkAction = true
        defer { applyingBulkAction = false }

        let backend = environment.backend(for: source)
        var changedAny = false
        for photo in targets {
            guard let index = photos.firstIndex(where: { $0.id == photo.id }) else { continue }
            let value: VerdictValue?
            do {
                value = try await backend.toggleFavourite(for: photo.id)
            } catch {
                continue
            }
            photos[index].flaggedForDeletion = false
            photos[index].verdictValue = value
            photos[index].verdictPush = value == nil ? nil : .pending
            changedAny = true
        }
        if changedAny {
            regroup()
            await refreshSummaryOnly()
            if source == .immich {
                schedulePush()
            }
        }
        exitSelectionMode()
    }

    /// Local mode only: bulk-stage or unstage selected photos for two-step Deletion Review.
    func bulkSetFlaggedForDeletion(_ flagged: Bool) async {
        guard source.allowsDeletion else { return }
        let targets = selectedPhotos.filter { $0.flaggedForDeletion != flagged }
        guard !targets.isEmpty, !applyingBulkAction else {
            exitSelectionMode()
            return
        }
        applyingBulkAction = true
        defer { applyingBulkAction = false }

        let now = environment.dateSource.now()
        var changedAny = false
        for photo in targets {
            guard let index = photos.firstIndex(where: { $0.id == photo.id }) else { continue }
            do {
                try await environment.localStore.setFlaggedForDeletion(flagged, for: photo.id)
            } catch {
                continue
            }
            photos[index].flaggedForDeletion = flagged
            if flagged {
                if photos[index].reviewedAt == nil {
                    photos[index].reviewedAt = now
                }
                if photos[index].verdictValue == .favourite {
                    photos[index].verdictValue = nil
                    photos[index].verdictPush = nil
                }
            }
            changedAny = true
        }
        if changedAny {
            regroup()
            await refreshSummaryOnly()
        }
        exitSelectionMode()
    }

    #if canImport(UIKit)
    /// Loads images for sharing in chronological order with bounded concurrency.
    /// Local mode loads crisp Apple Photos renders; Immich mode uses only cached on-device previews.
    func loadShareImages(for targets: [PhotoRow]) async -> [UIImage] {
        guard !targets.isEmpty else { return [] }
        let source = self.source
        let localLibrary = environment.localLibrary
        let localImageLoader = environment.localImageLoader
        let fileStore = environment.fileStore
        let imageStore = environment.imageStore
        let maxPixel: CGFloat = targets.count > 12 ? 2048 : 2400
        let batchSize = 4

        var ordered: [(Int, UIImage)] = []
        ordered.reserveCapacity(targets.count)

        var start = 0
        while start < targets.count {
            let end = min(start + batchSize, targets.count)
            let slice = Array(targets[start..<end])
            let baseIndex = start
            let batch = await withTaskGroup(of: (Int, UIImage?).self) { group in
                for (offset, row) in slice.enumerated() {
                    let idx = baseIndex + offset
                    group.addTask {
                        if source == .local {
                            let img = await localLibrary.image(for: row.id, maxPixel: maxPixel)
                                ?? localImageLoader.cachedImage(
                                    assetId: row.id,
                                    size: .preview,
                                    maxPixel: PhotoImageCachePolicy.viewerPreviewMaxPixel
                                )
                            return (idx, img)
                        } else {
                            let url = fileStore.url(assetId: row.id, month: row.month, size: .preview)
                            let fromDisk = UIImage(contentsOfFile: url.path)
                            if let fromDisk {
                                return (idx, fromDisk)
                            }
                            let img = await imageStore.image(
                                assetId: row.id,
                                month: row.month,
                                size: .preview,
                                maxPixel: PhotoImageCachePolicy.viewerPreviewMaxPixel
                            )
                            return (idx, img)
                        }
                    }
                }
                var results: [(Int, UIImage)] = []
                for await (idx, image) in group {
                    if let image {
                        results.append((idx, image))
                    }
                }
                return results
            }
            ordered.append(contentsOf: batch)
            start = end
        }
        return ordered.sorted { $0.0 < $1.0 }.map(\.1)
    }
    #endif

    private func refreshSummaryOnly() async {
        switch source {
        case .immich:
            summary = (try? await environment.repository.scopeSummaries())?.first { $0.key == month } ?? summary
        case .local:
            if let snap = try? await environment.localStore.snapshot() {
                summary = snap.months.first { $0.month == month }?.asScopeSummary() ?? summary
            }
        }
    }

    private var pushTask: Task<Void, Never>?

    /// Trigger: hearts changed in the Grid. One push a moment after the last tap, not one per
    /// tap: each push re-reads and verifies every pending photo against the server.
    private func schedulePush() {
        pushTask?.cancel()
        pushTask = Task {
            try? await Task.sleep(for: .milliseconds(1_500))
            guard !Task.isCancelled else { return }
            await environment.pushCoordinator.push(auto: true)
        }
    }

    func columns(regularWidth: Bool) -> Int {
        let stored = regularWidth
            ? environment.settings.gridColumnsRegular
            : environment.settings.gridColumnsCompact
        return GridGrouping.clampColumns(stored, regularWidth: regularWidth)
    }

    func setColumns(_ value: Int, regularWidth: Bool) {
        let clamped = GridGrouping.clampColumns(value, regularWidth: regularWidth)
        if regularWidth {
            environment.settings.gridColumnsRegular = clamped
        } else {
            environment.settings.gridColumnsCompact = clamped
        }
    }

    // MARK: - Grouping

    private var today: MonthKey { environment.dateSource.currentMonth }

    private func regroup() {
        days = GridGrouping.sections(from: photos + arriving, filter: filter).first?.days ?? []
    }

    /// The same columns Home's ribbon draws, minus the months there is no reason to hop to
    /// (whatever holds previews or pending verdicts, and the month on screen), and only the
    /// ones around the month on screen.
    private static func miniColumns(
        today: MonthKey,
        summaries: [ScopeSummary],
        showing: MonthKey
    ) -> [RibbonColumn] {
        let model = RibbonModel(today: today, summaries: summaries, counts: [])
        let worthAHop = model.columns.filter {
            $0.isLocal || $0.pending > 0 || $0.month == showing
        }
        return MonthNeighbours.around(showing, in: worthAHop, key: \.month)
    }
}
