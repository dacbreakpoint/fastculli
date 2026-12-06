import Foundation

/// Abstracts the persistence, metadata, and side-effect layer shared by the culling viewer, the
/// month start card, and the Grid across both Local iOS Photos and Immich.
protocol CullBackend: Sendable {
    var source: PhotoSource { get }

    func photos(in month: MonthKey) async -> [PhotoRow]
    /// Where this month was left. Pass it to `ContinuePoint` together with the month's photos.
    func savedCursor(for month: MonthKey) async -> SavedCursor
    func saveCursor(_ cursor: SavedCursor, for month: MonthKey) async

    func recordDecision(_ decision: VerdictBook.Decision, for id: String) async throws -> VerdictBook.Entry
    func clearVerdict(for id: String) async throws
    func undoDecision(_ entry: VerdictBook.Entry) async throws
    func toggleFavourite(for id: String) async throws -> VerdictValue?

    /// Local mode only: marks or unmarks a photo for the batched deletion review queue.
    /// Immich backends treat this as a no-op (Immich never deletes anything).
    func setFlaggedForDeletion(_ flagged: Bool, for id: String) async throws

    func details(for id: String) async -> PhotoDetails?
    func nextMonth(after current: MonthKey?) async -> NextMonth.Pick?
    func pendingChangeCount() async -> Int
    func flaggedForDeletionCount() async -> Int
    func finishSession() async
}

extension CullBackend {
    var allowsDeletion: Bool { source.allowsDeletion }
}
