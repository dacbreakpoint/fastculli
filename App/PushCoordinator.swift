import Foundation
import Observation
import SwiftUI

/// Runs pushes and owns the one question the app ever asks before writing: "this would
/// un-favourite N of your favourites — really?"
///
/// Triggers: app foreground, reachability regained, the end of a culling Session, the end card,
/// and the manual button. All of them land here, and all of them are refused while a guard
/// confirmation is open.
@MainActor
@Observable
final class PushCoordinator {
    private unowned let environment: AppEnvironment

    private(set) var pendingCount = 0
    private(set) var conflictCount = 0
    private(set) var busy = false
    private(set) var lastMessage: String? {
        didSet { if lastMessage != nil { lastMessageAt = environment.dateSource.now() } }
    }
    /// When `lastMessage` was set, so Home can show the newest event and only that one.
    private(set) var lastMessageAt: Date?
    /// When a push last carried a change to Immich, read off the push runs so it survives a
    /// relaunch: "Last on Immich today at 08:14". nil when nothing was ever pushed.
    private(set) var lastPushedAt: Date?
    /// When anything last finished well against the server, a push or a sync run: the chip's
    /// "Synced 08:40".
    private(set) var lastSyncedAt: Date?

    /// The push's last word as an event for the status strip.
    var latestEvent: StatusEvent? {
        guard let lastMessage, let lastMessageAt else { return nil }
        return StatusEvent(text: lastMessage, tone: .plain, at: lastMessageAt)
    }
    /// Counts the months whose previews went after a push. A tidy up frees space without moving
    /// `pendingCount`, so Home watches this to know its storage line has gone stale.
    private(set) var tidiedCount = 0
    /// Non-nil while the user is being asked about a mass un-favourite.
    var guardStop: PushEngine.GuardStop?
    /// A trigger landed while a push was out (the network came back while the one started in
    /// the tunnel was still timing out): run once more when it is done instead of dropping it.
    private var rerun = false

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    func refresh() async {
        let repository = environment.repository
        pendingCount = (try? await repository.pendingVerdictCount()) ?? pendingCount
        conflictCount = (try? await repository.conflicts().count) ?? conflictCount
        await refreshTimes()
    }

    /// Re-reads when Immich last got a change and when the server last finished a run. Home calls
    /// this on every refresh, since a download run moves the second without any push.
    func refreshTimes() async {
        let repository = environment.repository
        lastPushedAt = (try? await repository.lastSucceededRun(kind: .push, delivered: true)) ?? lastPushedAt
        lastSyncedAt = (try? await repository.lastSucceededRun()) ?? lastSyncedAt
    }

    /// `auto` pushes stay quiet: they say nothing when there is nothing to do and never nag.
    func push(auto: Bool = false, confirmed: Bool = false) async {
        guard !auto || environment.autoPushEnabled else { return }
        await refresh()
        if busy {
            rerun = true
            if !auto { lastMessage = "Already pushing…" }
            return
        }
        guard guardStop == nil || confirmed else { return }
        if auto {
            let decision = AutoPushPolicy.decide(
                configured: environment.isConfigured,
                pending: pendingCount,
                network: environment.network.status
            )
            guard decision.runs else { return }
        } else {
            guard environment.isConfigured else { return }
        }

        busy = true
        defer {
            busy = false
            if rerun {
                rerun = false
                Task { await self.push(auto: true) }
            }
        }

        let engine = PushEngine(
            client: (try? environment.makeClient()) ?? nil,
            database: environment.database,
            repository: environment.repository,
            dateSource: environment.dateSource
        )
        guard let engine else { return }

        let scopeMonths = ((try? await environment.repository.scopes()) ?? []).map(\.key)
        let report = await engine.push(months: scopeMonths, confirmedUnfavourites: confirmed)

        switch report.outcome {
        case .stoppedByGuard:
            guardStop = report.guardStop
        case .pushed:
            guardStop = nil
            // Previews go back only when the server really holds every verdict of this run. A
            // mismatch leaves its verdict pending, and nothing is let go of on a maybe.
            var freed: [MonthKey] = []
            var tidied: [MonthKey] = []
            if report.mismatches == 0, report.unverified == 0 {
                // A discard the user asked for that was waiting on this push goes now.
                (freed, tidied) = await removeAfterPush()
            }
            lastMessage = Self.pushedSentence(hearts: report.favourited, removed: report.unfavourited)
                + (report.conflicts > 0 ? " \(report.conflicts) conflict\(report.conflicts == 1 ? "" : "s") resolved, your decision won." : "")
                + (report.mismatches > 0 ? " \(report.mismatches) did not stick. They stay pending; see the log." : "")
                + (report.unverified > 0 ? " \(Plural.changes(report.unverified)) wait to be confirmed. That happens on its own when the network is back." : "")
                + discardedSentence(freed + tidied)
        case .nothingToDo:
            let tidied = await removeAfterPush().tidied
            if !auto {
                lastMessage = "Nothing to push." + discardedSentence(tidied)
            } else if !tidied.isEmpty {
                lastMessage = discardedSentence(tidied).trimmingCharacters(in: .whitespaces)
            }
        case .failed:
            // No server answered: the connection banner says so, and says what happens next.
            lastMessage = report.serverUnreachable ? nil : report.error
        }
        await refresh()
    }

    /// Removing previews is the other half of a push: a removal that waited for it goes, and
    /// with tidying up on, so does every month that is fully looked at and now has nothing left
    /// to hold its previews for. The sync coordinator runs it under its lock, so it never races
    /// a download of the same month.
    private func removeAfterPush() async -> (requested: [MonthKey], tidied: [MonthKey]) {
        let tidy = environment.settings.autoDiscard && environment.autoDiscardEnabled
        let removed = await environment.syncCoordinator.removeAfterPush(tidy: tidy)
        tidiedCount += removed.tidied.count + removed.requested.count
        return removed
    }

    /// "Pushed 3 hearts and 1 removed heart." in the glossary's words, no bracketed plurals.
    static func pushedSentence(hearts: Int, removed: Int) -> String {
        var parts: [String] = []
        if hearts > 0 { parts.append(Plural.hearts(hearts)) }
        if removed > 0 { parts.append("\(removed) removed heart\(removed == 1 ? "" : "s")") }
        guard !parts.isEmpty else { return "Nothing to push." }
        return "Pushed " + parts.joined(separator: " and ") + "."
    }

    private func discardedSentence(_ months: [MonthKey]) -> String {
        guard !months.isEmpty else { return "" }
        return " Removed the previews of \(months.map(MonthText.long).joined(separator: ", "))."
    }

    func confirmGuard() async {
        await push(confirmed: true)
    }

    func cancelGuard() {
        guardStop = nil
        lastMessage = "Push cancelled; your verdicts stay pending."
    }
}

/// A `PushEngine` needs a client; there is no push without one.
private extension PushEngine {
    init?(
        client: ImmichClient?,
        database: AppDatabase,
        repository: Repository,
        dateSource: DateSource
    ) {
        guard let client else { return nil }
        self.init(client: client, database: database, repository: repository, dateSource: dateSource)
    }
}
