import Foundation
import GRDB

/// The one SQLite database. Everything the engine knows lives here; files on disk are keyed by
/// Asset id and are reconstructible from the server at any time.
struct AppDatabase: Sendable {
    let writer: any DatabaseWriter

    init(writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    /// A database at a path on disk (the app) — the directory must exist.
    static func onDisk(at url: URL) throws -> AppDatabase {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        configuration.busyMode = .timeout(5)
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        return try AppDatabase(writer: queue)
    }

    /// An in-memory database — only for pure tests that need a schema but no file.
    static func inMemory() throws -> AppDatabase {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        return try AppDatabase(writer: try DatabaseQueue(configuration: configuration))
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1") { db in
            try db.create(table: "scope") { t in
                t.primaryKey("month", .text)
                t.column("state", .text).notNull()
                t.column("serverCount", .integer)
                t.column("enumeratedAt", .datetime)
                t.column("lastSyncAt", .datetime)
                t.column("cursorIndex", .integer).notNull().defaults(to: 0)
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "asset") { t in
                t.primaryKey("id", .text)
                t.column("scopeMonth", .text).notNull().indexed()
                t.column("fileCreatedAt", .datetime).notNull()
                t.column("localDateTime", .datetime).notNull()
                t.column("width", .integer).notNull()
                t.column("height", .integer).notNull()
                t.column("thumbhash", .text)
                t.column("checksum", .text)
                t.column("serverFavorite", .boolean).notNull()
                t.column("favoriteAtSync", .boolean)
                t.column("updatedAt", .datetime).notNull()
                t.column("missingSince", .datetime)
                t.column("reviewedAt", .datetime)
            }
            try db.create(
                index: "asset_on_scopeMonth_fileCreatedAt",
                on: "asset",
                columns: ["scopeMonth", "fileCreatedAt"]
            )

            try db.create(table: "localCopy") { t in
                t.primaryKey("assetId", .text)
                    .references("asset", onDelete: .cascade)
                t.column("state", .text).notNull().indexed()
                t.column("attempts", .integer).notNull().defaults(to: 0)
                t.column("failed", .boolean).notNull().defaults(to: false)
                t.column("previewBytes", .integer)
                t.column("thumbnailBytes", .integer)
                t.column("lastError", .text)
                t.column("updatedAt", .datetime).notNull()
            }

            try db.create(table: "verdict") { t in
                t.primaryKey("assetId", .text)
                    .references("asset", onDelete: .cascade)
                t.column("value", .text).notNull()
                t.column("decidedAt", .datetime).notNull()
                t.column("push", .text).notNull().indexed()
            }

            try db.create(table: "syncRun") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("kind", .text).notNull()
                t.column("startedAt", .datetime).notNull()
                t.column("finishedAt", .datetime)
                t.column("queued", .integer).notNull().defaults(to: 0)
                t.column("done", .integer).notNull().defaults(to: 0)
                t.column("failed", .integer).notNull().defaults(to: 0)
                t.column("bytes", .integer).notNull().defaults(to: 0)
                t.column("outcome", .text).notNull()
                t.column("detail", .text)
            }

            try db.create(table: "logEntry") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("at", .datetime).notNull().indexed()
                t.column("level", .text).notNull()
                t.column("message", .text).notNull()
                t.column("assetId", .text)
                t.column("runId", .integer)
                // Exactly one summary line per SyncRun; per-asset lines carry an assetId.
                t.column("summary", .boolean).notNull().defaults(to: false)
            }

            try db.create(table: "sizeSamples") { t in
                t.primaryKey("id", .integer)
                t.column("previewCount", .integer).notNull().defaults(to: 0)
                t.column("previewBytes", .integer).notNull().defaults(to: 0)
                t.column("thumbnailCount", .integer).notNull().defaults(to: 0)
                t.column("thumbnailBytes", .integer).notNull().defaults(to: 0)
            }
            try db.execute(
                sql: "INSERT INTO sizeSamples (id, previewCount, previewBytes, thumbnailCount, thumbnailBytes) VALUES (1, 0, 0, 0, 0)"
            )
        }

        migrator.registerMigration("v2") { db in
            // Server counts per month, so the ribbon can draw them to scale without enumerating
            // them. A cache: safe to drop, refilled within a day.
            try db.create(table: "monthCount") { t in
                t.primaryKey("month", .text)
                t.column("serverCount", .integer).notNull()
                t.column("countedAt", .datetime).notNull()
            }
        }

        migrator.registerMigration("v3") { db in
            // Hearts per month from the same one-call count, so an unopened month can draw them.
            try db.alter(table: "monthCount") { t in
                t.add(column: "favouriteCount", .integer).notNull().defaults(to: 0)
            }
        }

        migrator.registerMigration("v4") { db in
            // "Mark as done": when a month was declared culled elsewhere, which is also the
            // stamp on the reviewed marks it wrote, so "Reopen month" takes back only those.
            try db.alter(table: "scope") { t in
                t.add(column: "markedDoneAt", .datetime)
            }
        }

        migrator.registerMigration("v5") { db in
            // The Scope's state machine goes. What a month is doing is read off its copies; the
            // two facts the copies cannot tell stay, as stamps. A `blocked` Scope was waiting
            // for a push to finish a removal, a `discarding` one died half way through it.
            try db.alter(table: "scope") { t in
                t.add(column: "discardRequestedAt", .datetime)
                t.add(column: "discardingSince", .datetime)
            }
            try db.execute(sql: "UPDATE scope SET discardRequestedAt = CURRENT_TIMESTAMP WHERE state = 'blocked'")
            try db.execute(sql: "UPDATE scope SET discardingSince = CURRENT_TIMESTAMP WHERE state = 'discarding'")
            try db.alter(table: "scope") { t in
                t.drop(column: "state")
            }
        }

        migrator.registerMigration("v6") { db in
            // A download asked for while the network said no. Kept on the Scope rather than in
            // memory, so the promise "it starts on its own" survives iOS ending the app.
            try db.alter(table: "scope") { t in
                t.add(column: "downloadAskedAt", .datetime)
            }
        }

        migrator.registerMigration("v7") { db in
            // On-device Apple Photos culling state: completely separate from Immich's sync tables.
            try db.create(table: "localScope") { t in
                t.primaryKey("month", .text)
                t.column("cursorIndex", .integer).notNull().defaults(to: 0)
                t.column("markedDoneAt", .datetime)
            }

            try db.create(table: "localPhotoState") { t in
                t.primaryKey("assetId", .text)
                t.column("month", .text).notNull().indexed()
                t.column("reviewedAt", .datetime)
                t.column("verdictValue", .text)
                t.column("verdictDecidedAt", .datetime)
                t.column("flaggedForDeletion", .boolean).notNull().defaults(to: false).indexed()
                t.column("flaggedAt", .datetime)
            }
        }

        migrator.registerMigration("v8") { db in
            // Store Immich's deviceAssetId (PHAsset.localIdentifier) on synced assets so optional
            // Immich -> Local reviewed-status sync can match instantaneously offline.
            try db.alter(table: "asset") { t in
                t.add(column: "deviceAssetId", .text)
            }
        }

        migrator.registerMigration("v9") { db in
            // Where a month was left, as the photo rather than its position. A position goes stale
            // the moment photos before it are deleted or arrive; see `ContinuePoint`.
            try db.alter(table: "scope") { t in
                t.add(column: "cursorAssetId", .text)
            }
            try db.alter(table: "localScope") { t in
                t.add(column: "cursorAssetId", .text)
            }
        }

        return migrator
    }
}
