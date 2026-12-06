import Foundation
import GRDB

/// "Re-check": ask the server what changed in a month since the last sync, rather than walking it
/// all again. New ids are queued for download; changed favourite flags are taken only where the
/// user has not decided anything.
struct RecheckEngine: Sendable {
    let client: ImmichClient
    let database: AppDatabase
    let repository: Repository
    let dateSource: DateSource

    struct Result: Sendable, Equatable {
        var month: MonthKey
        var since: Date?
        var changed: Int
        var added: Int
        var queued: Int
    }

    @discardableResult
    func recheck(_ month: MonthKey, fileStore: FileStore, space: any SpaceProvider) async throws -> Result {
        let runId = try await repository.startRun(kind: .recheck)
        let scope = try await repository.scope(month)
        let since = scope?.lastSyncAt

        let enumerator = Enumerator(
            client: client, database: database, repository: repository, dateSource: dateSource
        )
        let enumerated = try await enumerator.enumerate(month, updatedAfter: since, runId: runId)

        let engine = DownloadEngine(
            client: client,
            database: database,
            repository: repository,
            fileStore: fileStore,
            space: space,
            dateSource: dateSource
        )
        let queued = try await engine.enqueue(months: [month])

        try await database.writer.write { db in
            if var scope = try Scope.fetchOne(db, key: month.string) {
                scope.lastSyncAt = dateSource.now()
                try scope.update(db)
            }
        }

        let result = Result(
            month: month,
            since: since,
            changed: enumerated.seen,
            added: enumerated.added,
            queued: queued
        )
        try await repository.finishRun(
            runId, outcome: .succeeded, queued: queued, done: enumerated.seen
        )
        await repository.log(
            .info,
            "Re-checked \(month.string)"
                + (since.map { _ in " for changes since the last sync" } ?? "")
                + ": \(enumerated.seen) changed, \(enumerated.added) new, \(queued) queued",
            runId: runId,
            summary: true
        )
        return result
    }
}
