import Foundation
import GRDB
import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// One culling Session: the ordered list, the cursor, the undo stack, and the writes the reducer's
/// effects ask for. The reducer stays pure; everything that touches the database, PhotoKit, or
/// the device happens here through the `CullBackend` abstraction.
@MainActor
@Observable
final class CullSession {
    let environment: AppEnvironment
    let source: PhotoSource
    let backend: any CullBackend

    private(set) var state: CullState
    /// Parallel to `state.photos`, for drawing: same ids, same order.
    private(set) var rows: [PhotoRow]
    /// What just happened to the photo on screen, drawn as a heart (or trash) that blooms where
    /// the thumb tapped. Identifiable so two decisions in a row both bloom.
    private(set) var confirmation: Confirmed?
    private(set) var bumping = false
    /// The zone guide, shown over the first photo of a Session until the first decision.
    private(set) var coachVisible: Bool

    struct Confirmed: Identifiable, Equatable {
        let id = UUID()
        var kind: CullEffect.Confirmation
        /// Where the tap that caused it landed; nil for buttons and keyboard, which bloom from
        /// the controls instead.
        var point: CGPoint?
    }
    /// When the Session began and when it last reached its end, for the end card's pace.
    let startedAt: Date
    private(set) var endedAt: Date?
    /// The photos this Session moved past or decided about, each counted once.
    private(set) var lookedAt: Set<String> = []
    /// What of the month is here and what is still coming down, while the Session watches an
    /// Immich month that is downloading. nil when it watches nothing (and always nil for Local).
    private(set) var arrivals: MonthArrivals?
    /// Pending favourite changes waiting to be pushed (Immich) or saved (Local Photos).
    private(set) var pendingVerdictCount = 0
    /// Local mode only: total photos currently marked for deletion across the local library.
    private(set) var flaggedForDeletionCount = 0
    /// Local mode only: true while applying pending favourite changes to Apple Photos.
    private(set) var applyingLocalChanges = false
    /// Local mode only: transient feedback message on the end card (e.g. error or saved count).
    private(set) var localEndNote: String?
    /// The photo whose heart the origin library already holds and the thumb just asked to take
    /// away. The viewer shows a small ask beside the zone; nothing is written until it is answered.
    private(set) var removalAsk: String?

    var methodKind: CullingMethodKind = .zones
    /// Browsing from the Grid rather than culling: the photos page, nothing is ever written.
    let readOnly: Bool

    var allowsDeletion: Bool { source.allowsDeletion }

    private var method: any CullingMethod { CullingMethodFactory.make(methodKind) }
    private var confirmationTask: Task<Void, Never>?
    /// Where the last tap of a culling method landed, handed on to the bloom.
    private var tapPoint: CGPoint?
    private var arrivalsTask: Task<Void, Never>?
    /// The last write handed to the backend. Each one waits for the one before, so an undo
    /// always finds the decision it takes back already written down.
    private var lastWrite: Task<Void, Never>?
    /// What each photo's newest decision of this Session replaced, for undo.
    private var written: [String: VerdictBook.Entry] = [:]
    /// Cached camera/file metadata for the Session so flipping back to a photo does not ask again.
    private var detailsCache: [String: PhotoDetails] = [:]

    func details(for id: String) async -> PhotoDetails? {
        if let known = detailsCache[id] { return known }
        guard let fetched = await backend.details(for: id) else { return nil }
        detailsCache[id] = fetched
        return fetched
    }

    init(
        environment: AppEnvironment,
        source: PhotoSource = .immich,
        order: [PhotoRow],
        startAt: String?,
        readOnly: Bool = false
    ) {
        self.environment = environment
        self.source = source
        self.backend = environment.backend(for: source)
        self.rows = order
        self.readOnly = readOnly
        self.coachVisible = !readOnly && environment.settings.showZoneGuide
        self.startedAt = environment.dateSource.now()
        let index = startAt.flatMap { id in order.firstIndex { $0.id == id } } ?? 0
        self.state = CullState(photos: order.map(CullPhoto.init), cursor: index)
    }

    // MARK: - Reading

    var current: PhotoRow? {
        rows.indices.contains(state.cursor) ? rows[state.cursor] : nil
    }

    /// The photo `offset` places from the cursor, for the pages that slide in beside the current
    /// one while it is being dragged. Nil past either end.
    func row(offset: Int) -> PhotoRow? {
        let index = state.cursor + offset
        return rows.indices.contains(index) ? rows[index] : nil
    }

    /// The row with this Session's decision applied, so the badge is always right.
    var currentDecorated: PhotoRow? {
        guard var row = current, let photo = state.current else { return nil }
        row.verdictValue = photo.verdict
        row.verdictPush = photo.verdict == nil ? nil : .pending
        row.flaggedForDeletion = photo.flaggedForDeletion
        return row
    }

    var context: CullingContext {
        CullingContext(
            mirrored: environment.settings.mirrorZones,
            zoomed: state.zoomed,
            allowsDeletion: allowsDeletion
        )
    }

    var currentMonth: MonthKey? { current?.month }

    var monthCounts: (reviewed: Int, total: Int, favourites: Int, deletions: Int) {
        guard let month = currentMonth else { return (0, 0, 0, 0) }
        let inMonth = rows.indices.filter { rows[$0].month == month }
        let reviewed = inMonth.count { rows[$0].isReviewed }
        let favourites = inMonth.count { state.photos[$0].isFavourite }
        let deletions = inMonth.count { state.photos[$0].flaggedForDeletion }
        return (reviewed, inMonth.count, favourites, deletions)
    }

    /// The optional verdict trail: the last six decisions of this Session, newest first.
    var trail: [CullPhoto] { state.trail() }

    /// The running tally under the counter: hearts in the month on screen.
    var heartCount: Int { monthCounts.favourites }

    /// How far through the Session the cursor is, for the line under the status bar.
    var progress: Double {
        guard !rows.isEmpty else { return 0 }
        return Double(min(state.cursor + 1, rows.count)) / Double(rows.count)
    }

    /// The Session sits at the last photo that has arrived of an Immich month still coming down.
    var isCaughtUp: Bool {
        source == .immich && state.atEnd && (arrivals?.isArriving ?? false)
    }

    /// True when the heart button would take a favourite away rather than add one.
    var currentIsFavourite: Bool { state.current?.isFavourite ?? false }

    /// True when the current photo is staged for deletion (Local mode only).
    var currentIsFlaggedForDeletion: Bool { state.current?.flaggedForDeletion ?? false }

    // MARK: - Input

    func handle(_ input: CullingInput) {
        guard let action = method.action(for: input, context: context) else { return }
        if case .tap(let point, _) = input { tapPoint = point } else { tapPoint = nil }
        send(action)
        tapPoint = nil
    }

    /// A dot of the trail: back to that photo, its heart showing, nothing decided on the way.
    func jump(to id: String) {
        send(.jumpBack(to: id))
    }

    func send(_ action: CullingAction) {
        switch action {
        case .setZoom, .dismissEndCard:
            break
        case .flagForDeletionAndNext, .toggleFlagForDeletion:
            guard allowsDeletion else { return }
            coachVisible = false
        default:
            // The guide has done its job the moment you use it.
            coachVisible = false
        }
        // Taking away a heart the origin library already holds is the one decision that is not
        // cheap to undo once saved, so it asks first. A heart you set yourself comes off without
        // asking.
        if case .toggleFavourite = action, !readOnly, removalAsk == nil,
           let current = state.current, !current.flaggedForDeletion,
           current.verdict == nil, current.serverFavourite {
            removalAsk = current.id
            haptic(.warning)
            return
        }
        removalAsk = nil
        let before = state.cursor
        let effects = CullReducer.reduce(&state, action)
        apply(effects)
        if state.cursor != before {
            persistCursor()
            prefetchNeighbours()
        }
    }

    // MARK: - Local End Card Action

    /// Local mode: applies all pending favourite changes in one `PHPhotoLibrary.performChanges`.
    func applyLocalFavorites() async {
        guard source == .local, !applyingLocalChanges else { return }
        applyingLocalChanges = true
        localEndNote = nil
        defer { applyingLocalChanges = false }
        await lastWrite?.value
        do {
            let count = try await environment.localStore.applyPendingFavorites()
            // Sync in-memory flags so the end card reflects the saved state immediately.
            for index in state.photos.indices where !state.photos[index].flaggedForDeletion {
                if let verdict = state.photos[index].verdict {
                    state.photos[index].serverFavourite = verdict.isFavourite
                    state.photos[index].verdict = nil
                    rows[index].serverFavorite = verdict.isFavourite
                    rows[index].verdictValue = nil
                    rows[index].verdictPush = nil
                }
            }
            await refreshCounts()
            if count > 0 {
                localEndNote = "Saved \(Plural.changes(count)) to Photos."
            }
        } catch {
            localEndNote = "Could not save changes to Photos."
        }
    }

    // MARK: - Effects

    private func apply(_ effects: [CullEffect]) {
        // A decision carries its own reviewed mark, written with it, so the mark that comes
        // alongside is not written a second time.
        let decided = Set(effects.compactMap { effect -> String? in
            switch effect {
            case .setVerdict(let id, _): return id
            case .setFlaggedForDeletion(let id, true): return id
            default: return nil
            }
        })
        for effect in effects {
            switch effect {
            case .setVerdict(let id, let value):
                guard !readOnly else { break }
                record(VerdictBook.Decision(value), for: id)
            case .clearVerdict(let id):
                guard !readOnly else { break }
                clearVerdict(id: id)
            case .undoVerdict(let id):
                guard !readOnly else { break }
                undoVerdict(id: id)
            case .setFlaggedForDeletion(let id, let flagged):
                guard !readOnly, allowsDeletion else { break }
                setFlaggedForDeletion(flagged, for: id)
            case .markReviewed(let id):
                guard !readOnly else { break }
                lookedAt.insert(id)
                guard !decided.contains(id) else { break }
                record(.pass, for: id)
            case .confirm(let kind):
                confirm(kind)
            case .haptic(let kind):
                haptic(kind)
                if kind == .bump { bump() }
            case .reachedEnd:
                endedAt = environment.dateSource.now()
                Task {
                    await self.lastWrite?.value
                    await self.refreshCounts()
                    if self.source == .immich {
                        await self.environment.pushCoordinator.refresh()
                    }
                }
            }
        }
    }

    /// Hand one write to the backend, after the ones before it.
    private func write(countsPending: Bool, _ work: @escaping @MainActor (any CullBackend) async throws -> Void) {
        let previous = lastWrite
        let backend = self.backend
        lastWrite = Task {
            await previous?.value
            try? await work(backend)
            if countsPending { await self.refreshCounts() }
        }
    }

    private func record(_ decision: VerdictBook.Decision, for id: String) {
        let index = rows.firstIndex { $0.id == id }
        // A pass on a photo already looked at changes nothing, so it is not written at all.
        if decision == .pass, index.map({ rows[$0].reviewedAt != nil }) ?? true { return }
        if let index, rows[index].reviewedAt == nil { rows[index].reviewedAt = environment.dateSource.now() }
        write(countsPending: decision != .pass) { backend in
            let entry = try await backend.recordDecision(decision, for: id)
            if decision != .pass { self.written[id] = entry }
        }
    }

    private func clearVerdict(id: String) {
        write(countsPending: true) { backend in
            self.written[id] = nil
            try await backend.clearVerdict(for: id)
        }
    }

    private func undoVerdict(id: String) {
        write(countsPending: true) { backend in
            guard let entry = self.written.removeValue(forKey: id) else { return }
            try await backend.undoDecision(entry)
            if let index = self.rows.firstIndex(where: { $0.id == id }) {
                self.rows[index].reviewedAt = entry.reviewedBefore
            }
        }
    }

    private func setFlaggedForDeletion(_ flagged: Bool, for id: String) {
        if flagged {
            UserDefaults.standard.set(true, forKey: "local.hasFlaggedDeletion")
        }
        if let index = rows.firstIndex(where: { $0.id == id }) {
            rows[index].flaggedForDeletion = flagged
            if flagged, rows[index].reviewedAt == nil {
                rows[index].reviewedAt = environment.dateSource.now()
            }
        }
        write(countsPending: true) { backend in
            try await backend.setFlaggedForDeletion(flagged, for: id)
        }
    }

    private func refreshCounts() async {
        pendingVerdictCount = await backend.pendingChangeCount()
        flaggedForDeletionCount = await backend.flaggedForDeletionCount()
    }

    private func confirm(_ kind: CullEffect.Confirmation) {
        confirmationTask?.cancel()
        confirmation = Confirmed(kind: kind, point: tapPoint)
        confirmationTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self.confirmation = nil
        }
    }

    /// The ask was answered yes: the heart comes off, the way the reducer always did it.
    func confirmRemoval() {
        guard let id = removalAsk, state.current?.id == id else { removalAsk = nil; return }
        removalAsk = nil
        let effects = CullReducer.reduce(&state, .toggleFavourite)
        apply(effects)
    }

    func cancelRemoval() {
        removalAsk = nil
    }

    /// Bring the guide back from the HUD, for when you hand the phone to someone else.
    func showCoach() {
        guard !readOnly else { return }
        coachVisible = true
    }

    /// The guide sits over the first photo, so the first tap only puts it away.
    func dismissCoach() {
        coachVisible = false
    }

    private func bump() {
        bumping = true
        Task {
            try? await Task.sleep(for: .milliseconds(140))
            self.bumping = false
        }
    }

    private func haptic(_ kind: CullEffect.Haptic) {
        #if canImport(UIKit)
        switch kind {
        case .success:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .bump:
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.6)
        case .warning:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        #endif
    }

    // MARK: - Cursor and prefetch

    /// Cursor per month, so each month remembers where you stopped.
    private func persistCursor() {
        guard !readOnly, let month = currentMonth, let current else { return }
        let indexInMonth = rows.filter { $0.month == month }.firstIndex { $0.id == current.id } ?? 0
        let cursor = SavedCursor(photoId: current.id, index: indexInMonth)
        let backend = self.backend
        Task {
            await backend.saveCursor(cursor, for: month)
        }
    }

    /// n−2 … n+2 decoded and waiting at the exact preview bucket `CullView` draws, so flipping is instant.
    func prefetchNeighbours() {
        let window = (state.cursor - 2)...(state.cursor + 2)
        let neighbours = window
            .filter { rows.indices.contains($0) && $0 != state.cursor }
            .map { (assetId: rows[$0].id, month: rows[$0].month) }
        let loader = environment.imageLoader(for: source)
        Task {
            await loader.prefetch(
                neighbours,
                size: .preview,
                maxPixel: PhotoImageCachePolicy.viewerPreviewMaxPixel
            )
        }
    }

    // MARK: - A month that is still coming down (Immich only)

    func watchArrivals(of month: MonthKey) {
        guard !readOnly, source == .immich else { return }
        arrivalsTask?.cancel()
        let watch = environment.repository.watchArrivals(in: month)
        arrivalsTask = Task { [weak self] in
            do {
                for try await value in watch {
                    guard let self, !Task.isCancelled else { return }
                    await self.arrived(value, in: month)
                }
            } catch {
                // The database went away under the watch; the Session simply stops growing.
            }
        }
    }

    private func arrived(_ value: MonthArrivals, in month: MonthKey) async {
        arrivals = value
        let walked = rows.count { $0.month == month }
        guard value.here > walked,
              let fresh = try? await environment.repository.photos(in: [month], localOnly: true)
        else { return }
        let known = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byId = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let before = state.cursor
        guard state.absorb(fresh.map(CullPhoto.init)) > 0 else { return }
        rows = state.photos.compactMap { known[$0.id] ?? byId[$0.id] }
        if state.atEnd, !state.isLast {
            send(.dismissEndCard)
            send(.next)
        } else if state.cursor != before {
            persistCursor()
        }
        prefetchNeighbours()
    }

    /// Wait for pending writes and hand off to the backend.
    func finish() async {
        arrivalsTask?.cancel()
        arrivalsTask = nil
        await lastWrite?.value
        await refreshCounts()
        await backend.finishSession()
    }
}
