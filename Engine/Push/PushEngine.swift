import Foundation
import GRDB

/// Sends pending Verdicts to Immich as `isFavorite` updates, then re-reads to confirm.
///
/// Four rules are structural rather than checked:
/// 1. The ids come from `Verdict.push == pending` only, so a missing heart can never be read as
///    "not favourite".
/// 2. Favourites and un-favourites are two different calls; `AssetBulkFavoriteUpdate` carries one
///    Bool, so a mixed call cannot be expressed.
/// 3. The un-favourite guard runs before anything is sent, and stops the whole push, not just the
///    un-favourite half.
/// 4. Nothing is written down until the server has been asked and re-read. A Verdict is marked
///    `pushed` only once the re-read agrees; a transport error, a 5xx or a flag the server did
///    not store all leave it `pending`, so the next push carries it again and the month is not
///    done and cannot be tidied away.
/// 5. A Verdict the pre-push read finds already on Immich (a push whose answer was lost in a
///    tunnel, a heart also set in the web app) is written down as `pushed` without travelling.
///    That only ever sends fewer ids, never more.
/// 6. The one exception to rule 4: a Verdict on a photo the server no longer has. Immich
///    access-checks every id in the bulk call, so sending it would fail the whole push, and no
///    re-read can ever agree with it. It is settled once, with a line saying why, and left out
///    of the calls, so it neither travels again nor keeps its month from being done.
struct PushEngine: Sendable {
    let client: ImmichClient
    let database: AppDatabase
    let repository: Repository
    let dateSource: DateSource
    /// Immich puts no limit on `ids`, but it access-checks every one. Keep the batches modest.
    var batchSize: Int = 200
    /// Reads in flight at once, before and after the push. One at a time, a few hundred reads
    /// did not fit in the half minute a station stop or the trip to the pocket gives.
    var readConcurrency: Int = 6

    // MARK: - Types

    struct GuardStop: Sendable, Equatable {
        var unfavouriteCount: Int
        var threshold: Int
        /// Favourites the app knows the server holds in the months it has walked.
        var serverFavouritesKnown: Int

        var message: String {
            "This push would un-favourite \(unfavouriteCount) of the \(serverFavouritesKnown) favourites FastCulli knows about on Immich. That is more than the \(threshold) it will send without asking."
        }
    }

    enum Outcome: String, Sendable, Equatable {
        case pushed
        case nothingToDo
        case stoppedByGuard
        case failed
    }

    struct Report: Sendable, Equatable {
        var outcome: Outcome
        var favourited: Int = 0
        var unfavourited: Int = 0
        var conflicts: Int = 0
        var mismatches: Int = 0
        /// Sent, but the connection dropped before Immich could be asked whether it stuck. They
        /// stay pending, and the next push confirms them from its first read without resending.
        var unverified: Int = 0
        var guardStop: GuardStop?
        var error: String?
        /// The push failed because no server answered, which the connection banner already says.
        var serverUnreachable = false
        var runId: Int64?
    }

    /// `max(1, min(20, ceil(0.10 × server favourites the app knows about)))`.
    static func guardThreshold(serverFavouritesKnown: Int) -> Int {
        max(1, min(20, Int(ceil(0.10 * Double(serverFavouritesKnown)))))
    }

    // MARK: - Reading

    func pendingVerdicts() async throws -> [Verdict] {
        try await database.writer.read { db in
            try Verdict.filter(Column("push") == PushState.pending.rawValue)
                .order(Column("decidedAt"))
                .fetchAll(db)
        }
    }

    /// The favourites the server is known to hold in the months the app has walked: the size
    /// the guard's threshold is measured against.
    func serverFavouritesKnown(in months: [MonthKey]) async throws -> Int {
        guard !months.isEmpty else { return 0 }
        return try await database.writer.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM asset WHERE serverFavorite = 1 AND scopeMonth IN \(months.sqlPlaceholders)",
                arguments: months.sqlArguments
            ) ?? 0
        }
    }

    // MARK: - Pushing

    /// Push everything pending. `confirmedUnfavourites` is the user answering the guard.
    func push(
        months: [MonthKey],
        confirmedUnfavourites: Bool = false
    ) async -> Report {
        let runId = try? await repository.startRun(kind: .push)
        do {
            let pending = try await pendingVerdicts()
            guard !pending.isEmpty else {
                try? await repository.finishRun(runId ?? -1, outcome: .succeeded, detail: "nothing pending")
                return Report(outcome: .nothingToDo, runId: runId)
            }

            let unfavouriteWanted = pending.filter { $0.value == .notFavourite }.count

            // The guard runs before a single request goes out, and stops the whole push.
            if unfavouriteWanted > 0, !confirmedUnfavourites {
                let known = try await serverFavouritesKnown(in: months)
                let threshold = Self.guardThreshold(serverFavouritesKnown: known)
                if unfavouriteWanted > threshold {
                    let stop = GuardStop(
                        unfavouriteCount: unfavouriteWanted,
                        threshold: threshold,
                        serverFavouritesKnown: known
                    )
                    await repository.log(.bad, "Push guard: " + stop.message + " Nothing was sent.", runId: runId, summary: true)
                    try? await repository.finishRun(
                        runId ?? -1, outcome: .blocked, queued: pending.count, detail: stop.message
                    )
                    return Report(outcome: .stoppedByGuard, guardStop: stop, runId: runId)
                }
            }

            // Photos the app has already written down as gone are not asked about again.
            let knownMissing = try await missingIds(among: pending.map(\.assetId))

            // Re-read what the server thinks right now, so a conflict is measured against fact.
            // Nothing is written yet: this is only what the push intends to write down.
            let (fresh, vanished) = try await reRead(
                ids: pending.map(\.assetId).filter { !knownMissing.contains($0) }
            )

            // Verdicts on photos the server no longer has travel with nobody: the bulk call
            // access-checks every id, and a re-read can never agree with them.
            let goneIds = knownMissing.union(vanished)
            let gone = pending.filter { goneIds.contains($0.assetId) }
            let live = pending.filter { !goneIds.contains($0.assetId) }

            let favouriteIds = live.filter { $0.value == .favourite }.map(\.assetId)
            let unfavouriteIds = live.filter { $0.value == .notFavourite }.map(\.assetId)
            let planned = try await plan(pending: live, fresh: fresh)

            // What Immich already holds needs no trip: the read just confirmed it.
            let toSend = live.filter { fresh[$0.assetId] != $0.value.isFavourite }

            // Two calls, never mixed, in batches.
            for batch in toSend.filter({ $0.value == .favourite }).map(\.assetId).chunked(into: batchSize) {
                try Task.checkCancellation()
                try await client.setFavorite(ids: batch, isFavorite: true)
            }
            for batch in toSend.filter({ $0.value == .notFavourite }).map(\.assetId).chunked(into: batchSize) {
                try Task.checkCancellation()
                try await client.setFavorite(ids: batch, isFavorite: false)
            }

            // Read back what was sent, then write down only what the server really holds.
            let checked = await verify(pending: toSend, runId: runId)
            let mismatched = checked.mismatched
            let unverified = checked.unverified
            let conflicts = try await apply(
                planned, leaveOut: mismatched.union(unverified), gone: gone, runId: runId
            )
            let mismatches = mismatched.count

            // Which photos went which way, one line per direction, so the log can answer "what
            // did it just do to my library" and the ids can be copied out.
            let heartedIds = favouriteIds.filter { !mismatched.contains($0) && !unverified.contains($0) }
            let removedIds = unfavouriteIds.filter { !mismatched.contains($0) && !unverified.contains($0) }
            if !heartedIds.isEmpty {
                await repository.log(.info, "Hearted on Immich (\(heartedIds.count)): \(heartedIds.joined(separator: ", "))", runId: runId)
            }
            if !removedIds.isEmpty {
                await repository.log(.info, "Hearts removed on Immich (\(removedIds.count)): \(removedIds.joined(separator: ", "))", runId: runId)
            }

            var message = "Pushed \(favouriteIds.count) favourite(s) and \(unfavouriteIds.count) un-favourite(s) as two separate calls"
            if conflicts > 0 { message += ", \(conflicts) conflict(s) resolved local-wins" }
            if !gone.isEmpty {
                message += ", \(gone.count) verdict(s) left out: those photos are no longer on the server"
            }
            if live.count > toSend.count {
                message += ", \(live.count - toSend.count) already on Immich and not sent again"
            }
            if !unverified.isEmpty {
                message += ", \(unverified.count) not confirmed yet: the connection dropped before Immich could be asked; they stay pending and are confirmed on the next push"
            }
            message += mismatches > 0
                ? ", \(mismatches) mismatch(es) after re-read; those verdicts stay pending"
                : unverified.isEmpty ? "; re-read confirmed" : ""
            await repository.log(
                mismatches > 0 ? .warn : unverified.isEmpty ? .ok : .info, message, runId: runId, summary: true
            )
            try? await repository.finishRun(
                runId ?? -1,
                outcome: mismatches > 0 ? .failed : unverified.isEmpty ? .succeeded : .paused,
                queued: pending.count,
                done: pending.count - mismatches - unverified.count,
                failed: mismatches
            )

            return Report(
                outcome: .pushed,
                favourited: favouriteIds.count,
                unfavourited: unfavouriteIds.count,
                conflicts: conflicts,
                mismatches: mismatches,
                unverified: unverified.count,
                runId: runId
            )
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            await repository.log(.bad, "Push failed: \(text)", runId: runId, summary: true)
            try? await repository.finishRun(runId ?? -1, outcome: .failed, detail: text)
            return Report(
                outcome: .failed,
                error: text,
                serverUnreachable: (error as? ImmichError)?.isTransport ?? false,
                runId: runId
            )
        }
    }

    /// What the server holds right now, and the ids it no longer has at all. Any other failure
    /// stops the push before anything is sent.
    private func reRead(ids: [String]) async throws -> (fresh: [String: Bool], vanished: Set<String>) {
        var fresh: [String: Bool] = [:]
        var vanished: Set<String> = []
        for (id, answer) in await read(ids) {
            switch answer {
            case .favourite(let value):
                fresh[id] = value
            case .gone:
                // The photo has left the server: there is nothing to push and nothing to verify.
                vanished.insert(id)
            case .refused(let error), .unreached(let error):
                throw error
            }
        }
        return (fresh, vanished)
    }

    private enum ReadAnswer: Sendable {
        case favourite(Bool)
        /// 404: the photo is no longer on the server.
        case gone
        /// The server answered with an error.
        case refused(ImmichError)
        /// The request never reached the server, or was cut off.
        case unreached(ImmichError)
    }

    /// One read per id, `readConcurrency` at a time. The first read that cannot reach the
    /// server stops new ones from starting: in a tunnel the rest would only wait out their
    /// timeouts. Ids that were never asked are missing from the answer.
    private func read(_ ids: [String]) async -> [String: ReadAnswer] {
        var answers: [String: ReadAnswer] = [:]
        var iterator = ids.makeIterator()
        await withTaskGroup(of: (String, ReadAnswer).self) { group in
            func start(_ id: String) {
                group.addTask {
                    do {
                        return (id, .favourite(try await client.asset(id: id).isFavorite))
                    } catch let error as ImmichError {
                        if error.isGone { return (id, .gone) }
                        return (id, error.isTransport ? .unreached(error) : .refused(error))
                    } catch {
                        return (id, .unreached(.transport(error.localizedDescription)))
                    }
                }
            }
            var started = 0
            while started < readConcurrency, let id = iterator.next() {
                start(id)
                started += 1
            }
            var lost = false
            while let (id, answer) = await group.next() {
                answers[id] = answer
                if case .unreached = answer { lost = true }
                if !lost, !Task.isCancelled, let next = iterator.next() { start(next) }
            }
        }
        return answers
    }

    /// The ids the app has already written down as gone from the server: a 404 on the preview
    /// download, or a full walk that no longer found them. There is nothing to push for those.
    private func missingIds(among ids: [String]) async throws -> Set<String> {
        guard !ids.isEmpty else { return [] }
        return try await database.writer.read { db in
            Set(
                try Asset
                    .filter(ids.contains(Column("id")) && Column("missingSince") != nil)
                    .select(Column("id"), as: String.self)
                    .fetchAll(db)
            )
        }
    }

    /// What the push will write down if the server takes it. Worked out before a single request
    /// goes out, and applied only afterwards, so a failed transfer leaves the database untouched.
    private struct Planned: Sendable {
        var verdict: Verdict
        var state: PushState
        /// What the user decided: what the asset row will say once this is written down.
        var wanted: Bool
        /// What the server said just before the push, for the conflict line.
        var onServer: Bool
    }

    /// Local wins, always. A conflict is the case worth telling the user about.
    private func plan(pending: [Verdict], fresh: [String: Bool]) async throws -> [Planned] {
        try await database.writer.read { db in
            var planned: [Planned] = []
            for verdict in pending {
                guard let asset = try Asset.fetchOne(db, key: verdict.assetId) else { continue }
                let wanted = verdict.value.isFavourite
                let onServer = fresh[verdict.assetId] ?? asset.serverFavorite
                let changedSinceDownload = asset.favoriteAtSync != nil && onServer != asset.favoriteAtSync
                let isConflict = changedSinceDownload && onServer != wanted
                planned.append(Planned(
                    verdict: verdict,
                    state: isConflict ? .conflict : .pushed,
                    wanted: wanted,
                    onServer: onServer
                ))
            }
            return planned
        }
    }

    /// Write the plan down, leaving out every id the re-read could not confirm: those Verdicts
    /// stay `pending` and their asset rows keep saying what the server says. Returns the number
    /// of conflicts written, which is what the summary line counts.
    ///
    /// `gone` is settled in the same transaction: a Verdict on a photo the server no longer has
    /// is written down as `pushed` (there is nothing left to push it to) and the asset is marked
    /// missing, so it stops travelling and stops holding its month open.
    ///
    /// Culling goes on while a push is out: a heart taken back or changed in the meantime is a
    /// newer decision, so each Verdict is compared with the one the push set out with, and only
    /// an unchanged one is written down. The asset row says what Immich holds either way.
    ///
    /// An undo in that window can put back an older Verdict as it was, `pushed` included, while
    /// this push has just sent the opposite. Such a Verdict claims Immich holds it when Immich
    /// holds the reverse, so it goes back to `pending` and travels again.
    private func apply(
        _ planned: [Planned], leaveOut: Set<String>, gone: [Verdict], runId: Int64?
    ) async throws -> Int {
        let stamp = dateSource.now()
        let (conflicts, takenBack): ([Planned], [Planned]) = try await database.writer.write { db in
            var found: [Planned] = []
            var takenBack: [Planned] = []
            for item in planned {
                let current = try Verdict.fetchOne(db, key: item.verdict.assetId)
                let changed = current.map {
                    $0.value != item.verdict.value || $0.decidedAt != item.verdict.decidedAt
                } ?? false
                if let current, changed, current.push != .pending {
                    // Unconfirmed or confirmed, Immich may hold what this push sent: only a
                    // Verdict that agrees with a confirmed push can keep saying it is there.
                    let agrees = !leaveOut.contains(item.verdict.assetId)
                        && (current.value == .favourite) == item.wanted
                    if !agrees {
                        try db.execute(
                            sql: "UPDATE verdict SET push = ? WHERE assetId = ?",
                            arguments: [PushState.pending.rawValue, item.verdict.assetId]
                        )
                    }
                }
                guard !leaveOut.contains(item.verdict.assetId) else { continue }
                guard var asset = try Asset.fetchOne(db, key: item.verdict.assetId) else { continue }
                asset.serverFavorite = item.wanted
                asset.favoriteAtSync = item.wanted
                try asset.update(db)

                guard current != nil else {
                    takenBack.append(item)
                    continue
                }
                // Changed while the push was out: the newer decision travels next time.
                guard !changed else { continue }
                try db.execute(
                    sql: "UPDATE verdict SET push = ? WHERE assetId = ?",
                    arguments: [item.state.rawValue, item.verdict.assetId]
                )
                if item.state == .conflict { found.append(item) }
            }
            for verdict in gone {
                try db.execute(
                    sql: "UPDATE verdict SET push = ? WHERE assetId = ? AND decidedAt = ?",
                    arguments: [PushState.pushed.rawValue, verdict.assetId, verdict.decidedAt]
                )
                if var asset = try Asset.fetchOne(db, key: verdict.assetId), asset.missingSince == nil {
                    asset.missingSince = stamp
                    try asset.update(db)
                }
            }
            return (found, takenBack)
        }

        for item in takenBack {
            let what = item.wanted ? "the heart on" : "the removed heart on"
            await repository.log(
                .warn,
                "You took back \(what) \(item.verdict.assetId) while it was being pushed; Immich has it now. Change it again to send the other way.",
                assetId: item.verdict.assetId,
                runId: runId
            )
        }

        for verdict in gone {
            await repository.log(
                .warn,
                "\(verdict.assetId) is no longer on the server, nothing to push",
                assetId: verdict.assetId,
                runId: runId
            )
        }
        for conflict in conflicts {
            await repository.log(
                .warn,
                "Conflict on \(conflict.verdict.assetId): the server said \(conflict.onServer ? "favourite" : "not favourite"), you said \(conflict.wanted ? "favourite" : "not favourite") → local wins",
                assetId: conflict.verdict.assetId,
                runId: runId
            )
        }
        return conflicts.count
    }

    /// Read the pushed assets back. `mismatched`: the server answered and did not store it, or
    /// refused to say; each gets a line. `unverified`: the connection went before it could be
    /// asked; no line each, the summary says it once. Nothing may be written down for either.
    private func verify(
        pending: [Verdict], runId: Int64?
    ) async -> (mismatched: Set<String>, unverified: Set<String>) {
        let answers = await read(pending.map(\.assetId))
        var mismatched: Set<String> = []
        var unverified: Set<String> = []
        for verdict in pending {
            let wanted = verdict.value.isFavourite
            switch answers[verdict.assetId] {
            case .favourite(let actual):
                guard actual != wanted else { continue }
                mismatched.insert(verdict.assetId)
                await repository.log(
                    .bad,
                    "After the push the server still says \(verdict.assetId) is \(actual ? "a favourite" : "not a favourite"); expected \(wanted ? "a favourite" : "not a favourite")",
                    assetId: verdict.assetId,
                    runId: runId
                )
            case .gone, .refused:
                mismatched.insert(verdict.assetId)
                var why = "it is no longer on the server"
                if case .refused(let error) = answers[verdict.assetId] { why = error.errorDescription ?? "\(error)" }
                await repository.log(
                    .bad,
                    "Could not re-read \(verdict.assetId) after the push: \(why)",
                    assetId: verdict.assetId,
                    runId: runId
                )
            case .unreached, nil:
                unverified.insert(verdict.assetId)
            }
        }
        return (mismatched, unverified)
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return isEmpty ? [] : [self] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
