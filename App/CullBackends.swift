import Foundation
import GRDB

/// Immich implementation of `CullBackend`: delegates to the existing Immich GRDB tables,
/// `VerdictBook`, `ImmichClient`, and `PushCoordinator`. Never allows deletion.
struct ImmichCullBackend: CullBackend {
    let environment: AppEnvironment

    var source: PhotoSource { .immich }

    func photos(in month: MonthKey) async -> [PhotoRow] {
        (try? await environment.repository.photos(in: [month], localOnly: true)) ?? []
    }

    func savedCursor(for month: MonthKey) async -> SavedCursor {
        let database = environment.database
        let saved = try? await database.writer.read { db -> SavedCursor? in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT cursorIndex, cursorAssetId FROM scope WHERE month = ?",
                arguments: [month.string]
            ) else { return nil }
            return SavedCursor(photoId: row["cursorAssetId"], index: row["cursorIndex"] ?? 0)
        }
        return (saved ?? nil) ?? .none
    }

    func saveCursor(_ cursor: SavedCursor, for month: MonthKey) async {
        let database = environment.database
        try? await database.writer.write { db in
            try db.execute(
                sql: "UPDATE scope SET cursorIndex = ?, cursorAssetId = ? WHERE month = ?",
                arguments: [cursor.index, cursor.photoId, month.string]
            )
        }
    }

    func recordDecision(_ decision: VerdictBook.Decision, for id: String) async throws -> VerdictBook.Entry {
        try await environment.verdictBook.record(decision, for: id)
    }

    func clearVerdict(for id: String) async throws {
        try await environment.verdictBook.clear(id)
    }

    func undoDecision(_ entry: VerdictBook.Entry) async throws {
        try await environment.verdictBook.undo(entry)
    }

    func toggleFavourite(for id: String) async throws -> VerdictValue? {
        try await environment.verdictBook.toggleFavourite(id)
    }

    func setFlaggedForDeletion(_ flagged: Bool, for id: String) async throws {
        // Hard rule #1: Immich never deletes anything.
    }

    func details(for id: String) async -> PhotoDetails? {
        guard let client = try? await MainActor.run(body: { try environment.makeClient() }) else { return nil }
        guard let fetched = try? await client.asset(id: id) else { return nil }
        return PhotoDetails(immich: fetched)
    }

    func nextMonth(after current: MonthKey?) async -> NextMonth.Pick? {
        let summaries = (try? await environment.repository.scopeSummaries()) ?? []
        return NextMonth.pick(from: summaries, after: current)
    }

    func pendingChangeCount() async -> Int {
        (try? await environment.repository.pendingVerdictCount()) ?? 0
    }

    func flaggedForDeletionCount() async -> Int {
        0
    }

    func finishSession() async {
        await environment.pushCoordinator.refresh()
        await environment.pushCoordinator.push(auto: true)
    }
}

/// Local iOS Photos implementation of `CullBackend`: delegates to `LocalLibraryStore` and
/// `LocalPhotoLibrary`, supporting both pending favourites and deletion staging.
struct LocalCullBackend: CullBackend {
    let store: LocalLibraryStore

    var source: PhotoSource { .local }

    func photos(in month: MonthKey) async -> [PhotoRow] {
        await store.photos(in: month)
    }

    func savedCursor(for month: MonthKey) async -> SavedCursor {
        await store.savedCursor(for: month)
    }

    func saveCursor(_ cursor: SavedCursor, for month: MonthKey) async {
        await store.saveCursor(cursor, for: month)
    }

    func recordDecision(_ decision: VerdictBook.Decision, for id: String) async throws -> VerdictBook.Entry {
        try await store.recordDecision(decision, for: id)
    }

    func clearVerdict(for id: String) async throws {
        try await store.clearVerdict(for: id)
    }

    func undoDecision(_ entry: VerdictBook.Entry) async throws {
        try await store.undoDecision(entry)
    }

    func toggleFavourite(for id: String) async throws -> VerdictValue? {
        try await store.toggleFavourite(for: id)
    }

    func setFlaggedForDeletion(_ flagged: Bool, for id: String) async throws {
        try await store.setFlaggedForDeletion(flagged, for: id)
    }

    func details(for id: String) async -> PhotoDetails? {
        await store.library.details(for: id)
    }

    func nextMonth(after current: MonthKey?) async -> NextMonth.Pick? {
        await store.nextMonth(after: current)
    }

    func pendingChangeCount() async -> Int {
        await store.pendingFavoriteCount()
    }

    func flaggedForDeletionCount() async -> Int {
        await store.flaggedForDeletionCount()
    }

    func finishSession() async {
        // Local changes stay staged until the user taps "Save to Photos" or "Review & delete",
        // because each PhotoKit `performChanges` transaction raises a system confirmation sheet.
    }
}
