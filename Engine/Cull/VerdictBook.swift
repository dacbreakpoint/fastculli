import Foundation
import GRDB

/// The one place a decision about a photo is written down. The viewer and the Grid both come
/// here, so the rules that decide what a push will send live in one file rather than in every
/// screen that has a heart on it.
///
/// - A decision always writes a `pending` Verdict, so a Verdict that already reached Immich and
///   is changed again travels again.
/// - Deciding about a photo is reviewing it; a decision and its reviewed mark are one write.
/// - Undo puts back exactly what the photo carried before: the old Verdict with its own time and
///   push state, or no Verdict at all, and the reviewed mark as it was.
/// - Clearing only ever removes a Verdict. A heart Immich already holds comes off only through an
///   explicit `notFavourite` decision, never as a side effect of taking something back.
/// - Nothing here writes a Verdict for a photo nobody decided about.
struct VerdictBook: Sendable {
    let database: AppDatabase
    let dateSource: DateSource

    enum Decision: Sendable, Equatable {
        case favourite
        case notFavourite
        /// Looked at and left as it is: a reviewed mark and no Verdict.
        case pass

        init(_ value: VerdictValue) {
            self = value == .favourite ? .favourite : .notFavourite
        }

        var value: VerdictValue? {
            switch self {
            case .favourite: return .favourite
            case .notFavourite: return .notFavourite
            case .pass: return nil
            }
        }
    }

    /// One decision as it was written down, with what the photo carried before it: everything
    /// `undo` needs to put it back.
    struct Entry: Sendable, Equatable {
        var assetId: String
        var decision: Decision
        var before: Verdict?
        var reviewedBefore: Date?
        /// The Verdict the decision wrote; nil for a pass or a photo that is not in the database.
        var written: Verdict?
    }

    // MARK: - Writing

    @discardableResult
    func record(_ decision: Decision, for assetId: String) async throws -> Entry {
        let now = dateSource.now()
        return try await database.writer.write { db in
            try record(decision, for: assetId, at: now, in: db)
        }
    }

    /// Put the photo back to what it was before `entry`. Returns the Verdict it carries now.
    ///
    /// When the decision has already been pushed, Immich holds it, so the old Verdict cannot
    /// simply be put back as `pushed`: it goes back as a new `pending` decision and travels
    /// again. A photo that had no Verdict before is left with none, the way the push engine
    /// treats a heart taken back while it was out. When a newer decision has replaced this one,
    /// the newer one stands.
    @discardableResult
    func undo(_ entry: Entry) async throws -> Verdict? {
        let now = dateSource.now()
        return try await database.writer.write { db in
            let current = try Verdict.fetchOne(db, key: entry.assetId)
            if entry.decision != .pass {
                if current == entry.written {
                    try restore(entry.before, of: entry.assetId, in: db)
                } else if let current, let written = entry.written, current.value == written.value {
                    var again = entry.before
                    again?.decidedAt = now
                    again?.push = .pending
                    try restore(again, of: entry.assetId, in: db)
                } else {
                    return current
                }
            }
            if entry.reviewedBefore == nil {
                try db.execute(sql: "UPDATE asset SET reviewedAt = NULL WHERE id = ?", arguments: [entry.assetId])
            }
            return try Verdict.fetchOne(db, key: entry.assetId)
        }
    }

    /// Take a decision back: the photo goes back to whatever Immich says. Never writes a Verdict.
    func clear(_ assetId: String) async throws {
        try await database.writer.write { db in
            _ = try Verdict.deleteOne(db, key: assetId)
        }
    }

    /// The heart pressed without moving, from the viewer's table (`FavouriteToggle`): a decision
    /// already made is taken back, the server's own flag is turned over. Returns the Verdict the
    /// photo now carries, or nil when it went back to the server's flag.
    @discardableResult
    func toggleFavourite(_ assetId: String) async throws -> VerdictValue? {
        let now = dateSource.now()
        return try await database.writer.write { db in
            guard let asset = try Asset.fetchOne(db, key: assetId) else { return nil }
            let verdict = try Verdict.fetchOne(db, key: assetId)
            switch FavouriteToggle.outcome(verdict: verdict?.value, serverFavourite: asset.serverFavorite) {
            case .clear:
                _ = try Verdict.deleteOne(db, key: assetId)
                return nil
            case .set(let value):
                try record(Decision(value), for: assetId, at: now, in: db)
                return value
            }
        }
    }

    // MARK: - Inside a transaction

    @discardableResult
    private func record(_ decision: Decision, for assetId: String, at now: Date, in db: Database) throws -> Entry {
        // An id the database does not know is nobody's decision: nothing to write it against.
        guard let asset = try Asset.fetchOne(db, key: assetId) else {
            return Entry(assetId: assetId, decision: decision, before: nil, reviewedBefore: nil, written: nil)
        }
        let before = try Verdict.fetchOne(db, key: assetId)
        var written: Verdict?
        if let value = decision.value {
            try Verdict(assetId: assetId, value: value, decidedAt: now, push: .pending).save(db)
            // Read back rather than kept: the database stores times to the millisecond, and
            // `undo` recognises its own write by comparing with what is stored.
            written = try Verdict.fetchOne(db, key: assetId)
        }
        if asset.reviewedAt == nil {
            try db.execute(sql: "UPDATE asset SET reviewedAt = ? WHERE id = ?", arguments: [now, assetId])
        }
        return Entry(
            assetId: assetId, decision: decision, before: before, reviewedBefore: asset.reviewedAt, written: written
        )
    }

    private func restore(_ verdict: Verdict?, of assetId: String, in db: Database) throws {
        if let verdict {
            try verdict.save(db)
        } else {
            _ = try Verdict.deleteOne(db, key: assetId)
        }
    }
}
