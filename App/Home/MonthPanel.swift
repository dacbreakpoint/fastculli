import SwiftUI

/// The one thing a month asks for right now. Chosen from the database row, never from what an
/// engine thinks it is doing, so the panel and the ribbon always agree. The network only changes
/// the words and the verb: a month never offers a button that cannot work now, and a download
/// asked for while the network says no is queued rather than refused.
enum MonthPanelState: Equatable {
    /// Nothing counted yet, so there is no honest sentence to write.
    case counting
    /// Not counted, and no way to the server to count it: the month says what it waits for
    /// instead of a "Counting…" that cannot move.
    case uncounted(wait: ResumePolicy.Wait)
    /// Not on this phone, and never culled. `hearts` is what Immich holds as favourites there.
    /// `wait` is what keeps a download from starting now; the verb then queues the month.
    case notLocal(serverCount: Int, estimateBytes: Int, hearts: Int = 0, wait: ResumePolicy.Wait? = nil)
    /// A download runs for this month: `local` of `total` have arrived, and they can be culled.
    case downloading(local: Int, total: Int, hearts: Int = 0, patchy: Bool = false)
    /// Previews are queued, or the month was asked for, and the network says not now. They
    /// resume on their own; what has arrived can be culled meanwhile.
    case waiting(local: Int, total: Int, hearts: Int = 0, reason: ResumePolicy.Wait)
    /// Why a partially downloaded month is standing still rather than finishing right now.
    enum PauseCause: Equatable {
        /// Previews are queued or un-downloaded; tap Download more (or let resume finish them).
        case incomplete
        /// Previews failed after retries and are parked.
        case failed(Int)
        /// Not enough room above the storage reserve for the remaining previews.
        case storage(shortfallBytes: Int64)
    }

    /// Some previews came down, the rest is still on the server and nothing is running.
    case paused(local: Int, total: Int, cause: PauseCause = .incomplete)
    /// On this phone, nothing looked at yet. `hearts` are the favourites Immich already holds.
    case fresh(local: Int, hearts: Int, bytes: Int)
    case inProgress(reviewed: Int, local: Int, hearts: Int, bytes: Int)
    /// Fully looked at, with changes that are not on Immich yet. With a `wait` they cannot go
    /// now, and the panel says they go on their own instead of offering a push that would fail.
    case donePending(hearts: Int, pending: Int, bytes: Int, photos: Int, wait: ResumePolicy.Wait? = nil)
    /// Fully looked at, everything pushed, previews still here: the month can go.
    case doneLocal(hearts: Int, bytes: Int, photos: Int)
    /// Done and discarded. The hearts, the reviewed marks and the log stayed.
    case gone(hearts: Int, culledAt: Date?, photos: Int, wait: ResumePolicy.Wait? = nil)
    /// Months are being picked: the panel belongs to the pick, not to one month.
    case picking(months: [MonthKey], photos: Int, bytes: Int, assessment: StorageAssessment)

    /// What the primary button does; Home maps it onto the view model and the routes.
    enum Primary: Equatable {
        case none, download, startCulling, continueCulling, pushThenDiscard, discard, downloadPicked
        /// "Download 640 photos when online": pick the month and let the next way to the server
        /// bring it down.
        case queue
        /// "Cull the 88 here": the Session walks what has arrived while the rest comes down.
        case cullArrived
    }

    /// How the primary is drawn: the violet verb, the quiet one for a month that asks for
    /// nothing, or no button at all but a sentence, where the next step belongs to the network.
    enum Look: Equatable { case filled, quiet, sentence }

    /// - Parameters:
    ///   - downloading: a download runs for this month right now.
    ///   - wait: what the network has against a download or a push now; nil when nothing.
    ///   - patchy: the way to the server keeps dropping and coming back.
    ///   - asked: the month was picked and never walked: a download asked for that has not
    ///     started yet.
    init(
        summary: ScopeSummary?,
        count: MonthCount?,
        downloading: Bool = false,
        wait: ResumePolicy.Wait? = nil,
        patchy: Bool = false,
        asked: Bool = false,
        usableBytes: Int64? = nil,
        estimateBytes: (Int) -> Int
    ) {
        // A 0 the sync wrote onto a month whose photos are in the database is not a count.
        func total(_ summary: ScopeSummary) -> Int? {
            if let serverCount = summary.serverCount, serverCount > 0 || summary.assetCount == 0 { return serverCount }
            if summary.assetCount > 0 { return summary.assetCount }
            return count?.serverCount
        }
        guard let summary else {
            // No Scope: the month was never picked. The cache still knows how big it is.
            if let total = count?.serverCount {
                self = .notLocal(serverCount: total, estimateBytes: estimateBytes(total), hearts: count?.favouriteCount ?? 0, wait: wait)
            } else {
                self = wait.needsNetwork ? .uncounted(wait: wait!) : .counting
            }
            return
        }
        let hearts = summary.assetCount > 0 ? summary.favouriteCount : (count?.favouriteCount ?? summary.favouriteCount)
        // What a download would still bring: the photos the server has, never the ones it has
        // lost, so "Download 2 more" never asks for one that can never come.
        let reviewable = max(summary.reviewableCount, summary.localCount)
        // The network said no: the run in flight is about to stop, and no bytes flow meanwhile,
        // so the month already waits.
        if downloading, wait == nil, let all = total(summary) {
            let arriving = summary.assetCount > 0 ? reviewable : all
            self = .downloading(local: summary.localCount, total: max(arriving, summary.localCount), hearts: hearts, patchy: patchy)
            return
        }
        let photos = max(summary.assetCount, summary.localCount)
        if summary.localCount == 0 {
            guard let all = total(summary) else {
                self = wait.needsNetwork ? .uncounted(wait: wait!) : .counting
                return
            }
            // Looking happens only while the previews are here, so a looked-at month with
            // nothing local was discarded rather than never downloaded. "Gone" is the end of
            // the story though: a month discarded halfway through still asks to be downloaded.
            if summary.isDone {
                self = .gone(hearts: hearts, culledAt: summary.lastReviewedAt, photos: photos, wait: wait)
            } else if let wait, asked || summary.queuedCount > 0 {
                self = .waiting(local: 0, total: summary.assetCount > 0 ? reviewable : all, hearts: hearts, reason: wait)
            } else {
                self = .notLocal(serverCount: all, estimateBytes: estimateBytes(all), hearts: hearts, wait: wait)
            }
            return
        }
        if summary.isPartiallyLocal {
            if summary.queuedCount > 0, let wait {
                self = .waiting(local: summary.localCount, total: reviewable, hearts: hearts, reason: wait)
            } else {
                let remaining = max(0, reviewable - summary.localCount)
                let cause: PauseCause = {
                    if let usableBytes, remaining > 0 {
                        let needed = Int64(estimateBytes(remaining))
                        if needed > usableBytes {
                            return .storage(shortfallBytes: needed - usableBytes)
                        }
                    }
                    if summary.failedCount > 0 {
                        return .failed(summary.failedCount)
                    }
                    return .incomplete
                }()
                self = .paused(local: summary.localCount, total: reviewable, cause: cause)
            }
            return
        }
        // The work in front of the user is what is on this phone and not looked at yet, not the
        // month's reviewed count: a tidied month that receives one new photo has four reviewed
        // marks and one preview, and that one preview is the whole job. "Start culling" is
        // still only for a month nobody has ever opened; the tidied one says "Continue".
        let left = summary.unreviewedLocalCount
        if left == summary.localCount, summary.reviewedCount == 0 {
            self = .fresh(local: summary.localCount, hearts: hearts, bytes: summary.bytes)
        } else if left > 0 {
            self = .inProgress(
                reviewed: summary.localCount - left,
                local: summary.localCount,
                hearts: hearts,
                bytes: summary.bytes
            )
        } else if !summary.isFullyLookedAt {
            // Everything here has been looked at, but the month has not: the rest is on the
            // server still.
            self = .paused(local: summary.localCount, total: reviewable)
        } else if summary.pendingCount > 0 {
            self = .donePending(
                hearts: hearts,
                pending: summary.pendingCount,
                bytes: summary.bytes,
                photos: photos,
                // A push is a few kilobytes and goes on cellular, so Wi-Fi only holds nothing back.
                wait: wait == .wifi ? nil : wait
            )
        } else {
            self = .doneLocal(hearts: hearts, bytes: summary.bytes, photos: photos)
        }
    }

    // MARK: - Words

    /// The panel's heading when it is not one month: "3 months".
    var title: String? {
        guard case .picking(let months, _, _, _) = self else { return nil }
        return "\(months.count) month\(months.count == 1 ? "" : "s")"
    }

    /// Under the heading, small: "Jul, Aug, Sep".
    var subtitle: String? {
        guard case .picking(let months, _, _, _) = self else { return nil }
        return months.sorted().map(MonthText.short).joined(separator: ", ")
    }

    /// The heart count on the title row: "♥ 19 on Immich" for a month nobody has culled here,
    /// where the hearts are Immich's own, "♥ 74 hearts" once it has been. nil at zero, and for
    /// a pick or a month still counting.
    var titleHearts: (count: Int, detail: String)? {
        let count: Int
        let onImmich: Bool
        switch self {
        case .notLocal(_, _, let hearts, _), .downloading(_, _, let hearts, _), .waiting(_, _, let hearts, _),
             .fresh(_, let hearts, _):
            (count, onImmich) = (hearts, true)
        case .inProgress(_, _, let hearts, _), .donePending(let hearts, _, _, _, _), .doneLocal(let hearts, _, _),
             .gone(let hearts, _, _, _):
            (count, onImmich) = (hearts, false)
        case .counting, .uncounted, .paused, .picking:
            return nil
        }
        guard count > 0 else { return nil }
        return (count, onImmich ? "on Immich" : (count == 1 ? "heart" : "hearts"))
    }

    var sentence: String {
        switch self {
        case .counting:
            return "Counting…"
        case .uncounted(let wait):
            return "Not counted yet · counts on its own \(wait.when)"
        case .notLocal(let count, let bytes, let hearts, _):
            let heartClause = hearts > 0 ? " · \(Plural.hearts(hearts)) on Immich" : ""
            return "Not on this phone · \(Plural.photos(count)) on the server\(heartClause) · about \(ByteText.short(bytes))"
        case .downloading(let local, let total, _, let patchy):
            return "\(local) of \(total) here · \(patchy ? "patchy network, keeps going" : "continues in background")"
        case .waiting(let local, let total, _, let reason):
            return "\(local) of \(total) here · \(reason.title.lowercasedFirst)"
        case .paused(let local, let total, let cause):
            switch cause {
            case .storage(let shortfall):
                return "\(local) of \(total) on this phone · paused for storage, need \(ByteText.short(shortfall)) more free space"
            case .failed(let count):
                return "\(local) of \(total) on this phone · \(Plural.previews(count)) failed to download"
            case .incomplete:
                return "\(local) of \(total) on this phone · \(total - local) still to download"
            }
        case .fresh(let local, let hearts, _):
            return hearts > 0
                ? "\(local) on this phone · \(Plural.hearts(hearts)) on Immich · nothing looked at yet"
                : "\(local) on this phone · nothing looked at yet"
        case .inProgress(let reviewed, let local, let hearts, let bytes):
            return "\(reviewed) of \(local) looked at · \(Plural.hearts(hearts)) · \(ByteText.short(bytes)) on this phone"
        case .donePending(let hearts, let pending, _, _, _):
            return "Fully looked at · \(Plural.hearts(hearts)) · \(Plural.changes(pending)) not on Immich yet"
        case .doneLocal(let hearts, let bytes, _):
            return "Fully looked at · \(Plural.hearts(hearts)) on Immich · \(ByteText.short(bytes)) on this phone"
        case .gone(let hearts, let culledAt, _, _):
            guard let culledAt else {
                return "\(Plural.hearts(hearts)) on Immich · not on this phone"
            }
            return "Culled on \(MonthText.day(culledAt)) · \(Plural.hearts(hearts)) on Immich · not on this phone"
        case .picking(_, let photos, let bytes, let assessment):
            // "Free" means the same thing here as on the storage line: what the phone has left
            // after the download, not what is left above the reserve.
            let room = assessment.fits
                ? "leaves \(ByteText.short(max(0, assessment.freeBytes - Int64(bytes)))) free"
                : "\(ByteText.short(assessment.shortfallBytes)) more than there is room for"
            return "\(Plural.photos(photos)) · about \(ByteText.short(bytes)) · \(room)"
        }
    }

    /// One number with a glyph in front of it, for the row the panel draws instead of prose:
    /// a photo count, what has been looked at, what is on this phone.
    struct Stat: Equatable, Identifiable {
        enum Tint: Equatable { case ink, violet, muted }
        var symbol: String
        var value: String
        /// A small word after the value: "looked at", "on Immich", "of 340".
        var detail: String?
        var tint: Tint = .ink
        /// What VoiceOver reads for it.
        var label: String

        var id: String { symbol + value + (detail ?? "") }

        static func photos(_ n: Int, detail: String? = nil) -> Stat {
            Stat(symbol: "photo", value: n.formatted(), detail: detail, label: Plural.photos(n) + (detail.map { " \($0)" } ?? ""))
        }
        static func lookedAt(_ n: Int, of total: Int? = nil) -> Stat {
            let detail = total.map { "of \($0.formatted()) looked at" } ?? "looked at"
            return Stat(symbol: "eye", value: n.formatted(), detail: detail, tint: .muted, label: "\(n) \(detail)")
        }
        static func onPhone(_ bytes: Int) -> Stat {
            Stat(symbol: "arrow.down.circle", value: ByteText.short(bytes), detail: "on this phone", tint: .muted, label: "\(ByteText.short(bytes)) on this phone")
        }
        static func estimate(_ bytes: Int) -> Stat {
            Stat(symbol: "arrow.down.circle", value: "about \(ByteText.short(bytes))", tint: .muted, label: "about \(ByteText.short(bytes))")
        }
        static func culled() -> Stat {
            Stat(symbol: "checkmark.circle.fill", value: "Culled", tint: .violet, label: "fully looked at")
        }
    }

    /// The glyph row: the photos first, then what else the state has to count. The hearts are
    /// on the title row, so they are not said twice.
    var stats: [Stat] {
        switch self {
        case .counting, .uncounted:
            return []
        case .notLocal(let count, let bytes, _, _):
            return [.photos(count, detail: "on the server"), .estimate(bytes)]
        case .downloading(let local, let total, _, _), .waiting(let local, let total, _, _):
            return [.photos(local, detail: "of \(total.formatted()) here")]
        case .paused(let local, let total, _):
            return [.photos(local, detail: "of \(total.formatted()) here")]
        case .fresh(let local, _, let bytes):
            return [.photos(local), .onPhone(bytes)]
        case .inProgress(let reviewed, let local, _, let bytes):
            return [.photos(local), .lookedAt(reviewed, of: local), .onPhone(bytes)]
        case .donePending(_, _, let bytes, let photos, _), .doneLocal(_, let bytes, let photos):
            return [.photos(photos), .culled(), .onPhone(bytes)]
        case .gone(_, _, let photos, _):
            return [.photos(photos), .culled()]
        case .picking(_, let photos, let bytes, _):
            return [.photos(photos), .estimate(bytes)]
        }
    }

    /// What is left to say in words once the glyph row has the numbers; nil when nothing is.
    var tail: String? {
        switch self {
        case .counting:
            return "Counting…"
        case .uncounted(let wait):
            return wait.title
        case .notLocal:
            return "Not on this phone"
        case .downloading(_, _, _, let patchy):
            return patchy ? "Patchy network, keeps going" : "Continues in background"
        case .waiting(_, _, _, let reason):
            return reason.title
        case .inProgress, .doneLocal:
            return nil
        case .paused(let local, let total, let cause):
            switch cause {
            case .storage(let shortfall):
                return "Paused for storage · need \(ByteText.short(shortfall)) more free space"
            case .failed(let count):
                return "\(Plural.previews(count)) failed to download"
            case .incomplete:
                return "\(total - local) still to download"
            }
        case .fresh:
            return "Nothing looked at yet"
        case .donePending(_, let pending, _, _, _):
            return "\(Plural.changes(pending)) not on Immich yet"
        case .gone(_, let culledAt, _, _):
            guard let culledAt else { return "Previews already removed · not on this phone" }
            return "Culled on \(MonthText.day(culledAt)) · previews already removed"
        case .picking(_, _, let bytes, let assessment):
            return assessment.fits
                ? "Leaves \(ByteText.short(max(0, assessment.freeBytes - Int64(bytes)))) free"
                : "\(ByteText.short(assessment.shortfallBytes)) more than there is room for"
        }
    }

    var primaryTitle: String {
        switch self {
        case .counting: return "Counting…"
        case .uncounted(let wait): return "Counts on its own \(wait.when)"
        case .notLocal(let count, _, _, let wait):
            return wait.needsNetwork ? "Download \(Plural.photos(count)) when online" : "Download \(Plural.photos(count))"
        case .downloading(let local, _, _, _):
            return local > 0 ? "Cull the \(local) here" : "Downloading…"
        case .waiting(let local, _, _, let reason):
            return local > 0 ? "Cull the \(local) here" : "Starts on its own \(reason.when)"
        case .paused(let local, let total, _): return "Download \(total - local) more"
        case .fresh: return "Start culling"
        case .inProgress(let reviewed, let local, _, _): return "Continue · \(local - reviewed) left"
        case .donePending(_, let pending, _, _, let wait):
            if let wait { return "\(Plural.changes(pending)) \(wait.changesWait)" }
            return "Push \(Plural.changes(pending)), then remove previews"
        case .doneLocal(_, let bytes, _): return "Remove previews · \(ByteText.short(bytes))"
        case .gone(_, _, _, let wait): return wait.needsNetwork ? "Download again when online" : "Download again"
        case .picking(let months, _, _, _): return "Download \(months.count) month\(months.count == 1 ? "" : "s")"
        }
    }

    var primary: Primary {
        switch self {
        case .counting, .uncounted: return .none
        case .notLocal(_, _, _, let wait), .gone(_, _, _, let wait): return wait == nil ? .download : .queue
        case .downloading(let local, _, _, _), .waiting(let local, _, _, _): return local > 0 ? .cullArrived : .none
        case .paused: return .download
        case .fresh: return .startCulling
        case .inProgress: return .continueCulling
        case .donePending(_, _, _, _, let wait): return wait == nil ? .pushThenDiscard : .none
        case .doneLocal: return .discard
        case .picking: return .downloadPicked
        }
    }

    var primaryEnabled: Bool {
        switch self {
        case .counting, .uncounted: return false
        case .downloading(let local, _, _, _): return local > 0
        case .picking(_, _, _, let assessment): return assessment.fits
        default: return true
        }
    }

    /// A culled month asks for nothing, so its one verb is drawn quiet; where the next step
    /// belongs to the network there is no button, only the sentence.
    var primaryLook: Look {
        switch self {
        case .gone: return .quiet
        case .donePending(_, _, _, _, let wait) where wait != nil: return .sentence
        case .waiting(let local, _, _, _) where local == 0: return .sentence
        case .uncounted: return .sentence
        default: return .filled
        }
    }

    /// The verb starts a job, so it waits while another one runs. Culling is not a job.
    var primaryIsJob: Bool {
        switch primary {
        case .download, .queue, .pushThenDiscard, .discard, .downloadPicked: return true
        case .none, .startCulling, .continueCulling, .cullArrived: return false
        }
    }

    /// Culled and tidied away: the menu says so instead of offering a greyed-out verb.
    var previewsGone: Bool {
        if case .gone = self { return true }
        return false
    }

    /// The Grid needs previews to show.
    var gridEnabled: Bool {
        switch self {
        case .counting, .uncounted, .notLocal, .gone, .downloading, .picking: return false
        case .waiting(let local, _, _, _): return local > 0
        case .paused, .fresh, .inProgress, .donePending, .doneLocal: return true
        }
    }

    /// The secondary button is "Grid" everywhere except while downloading ("Pause": what has
    /// not arrived stays queued and resumes on the next way to the server) and while picking
    /// ("Clear").
    var showsPause: Bool {
        if case .downloading = self { return true }
        return false
    }

    var showsClear: Bool {
        if case .picking = self { return true }
        return false
    }

    /// The quiet line under the buttons. `wifiOnly` is the setting, which changes what a
    /// download is worth warning about; `autoRemove` is "tidy up on its own", which decides
    /// whether a push that waits takes the previews with it.
    func tertiary(wifiOnly: Bool, autoRemove: Bool = true) -> String? {
        switch self {
        case .notLocal(_, _, _, let wait):
            switch wait {
            case .network?: return "You are offline. Tap and the month is queued: it starts on its own when the network is back."
            case .server?: return "Your server does not answer. Tap and the month is queued: it starts on its own when it does."
            case .wifi?: return "Starts on Wi-Fi on its own."
            case nil: return wifiOnly ? "Over Wi-Fi only · change in Settings" : nil
            }
        case .picking:
            return wifiOnly ? "Over Wi-Fi only · change in Settings" : nil
        case .downloading(let local, _, _, let patchy):
            if patchy { return "If the signal drops it picks up where it stopped." }
            return local > 0 ? "It keeps going after you leave the app. Keep culling meanwhile." : "It keeps going after you leave the app."
        case .waiting(let local, _, _, let reason):
            // With nothing here yet, the sentence in place of the button already says it.
            return local > 0 ? "\(reason.resumes) The \(local) here are ready to cull." : nil
        case .paused(let local, _, let cause):
            switch cause {
            case .storage:
                return "Free up space or remove previews from another month in Storage. The \(local) here are still available in Grid."
            case .failed:
                return "Tap Download to retry the missing previews. The \(local) here are still available in Grid."
            case .incomplete:
                return nil
            }
        case .donePending(_, _, let bytes, _, let wait):
            if let wait {
                return autoRemove
                    ? "They push on their own, then the \(ByteText.short(bytes)) of previews are removed. Nothing to do here."
                    : "They push on their own \(wait.when). Nothing to do here."
            }
            return "Then \(ByteText.short(bytes)) come back · your hearts and the log stay"
        case .doneLocal:
            return "Your hearts and the log stay · download again any time"
        case .gone:
            return "Nothing left to remove: the previews went on their own after the push · download again any time"
        default:
            return nil
        }
    }

    /// Hearted and looked-at fractions for the thin track under the sentence.
    var track: (hearted: Double, seen: Double)? {
        switch self {
        case .inProgress(let reviewed, let local, let hearts, _):
            guard local > 0 else { return nil }
            // The same rule as the ribbon: every heart the app knows about draws, the ones
            // Immich already held included, and looked-at sits on top of them.
            let hearted = min(hearts, local)
            let seen = max(0, min(reviewed, local) - hearted)
            return (Double(hearted) / Double(local), Double(seen) / Double(local))
        case .fresh(let local, let hearts, _):
            guard local > 0, hearts > 0 else { return nil }
            return (Double(min(hearts, local)) / Double(local), 0)
        case .donePending(let hearts, _, _, let photos, _),
             .doneLocal(let hearts, _, let photos),
             .gone(let hearts, _, let photos, _):
            guard photos > 0 else { return nil }
            let hearted = Double(min(hearts, photos)) / Double(photos)
            return (hearted, 1 - hearted)
        default:
            return nil
        }
    }

    /// How much of a month on its way has arrived, and whether it is standing still waiting
    /// for the network: the bar under the sentence, violet while it moves, grey while it waits.
    var arrival: (fraction: Double, waiting: Bool)? {
        switch self {
        case .downloading(let local, let total, _, _):
            return total > 0 ? (Double(local) / Double(total), false) : nil
        case .waiting(let local, let total, _, _), .paused(let local, let total, _):
            return total > 0 ? (Double(local) / Double(total), true) : nil
        default:
            return nil
        }
    }

    /// Something is left to look at, so "Mark as done" has something to do.
    var canMarkDone: Bool {
        switch self {
        case .notLocal, .paused, .fresh, .inProgress, .downloading, .waiting:
            return true
        case .counting, .uncounted, .donePending, .doneLocal, .gone, .picking:
            return false
        }
    }

    /// What "Mark as done" will and will not do, under the question.
    var markDoneMessage: String {
        "For a month you already went through on Immich. The photos not looked at here count as passed, "
            + "your hearts on Immich stay exactly as they are and nothing is sent. Reopen it from this menu any time."
    }

    /// Something the user could do about this month now, which is what the default selection
    /// looks for.
    var asksForSomething: Bool {
        switch self {
        case .notLocal(let serverCount, _, _, _):
            // A month the server has no photos for offers a download of nothing.
            return serverCount > 0
        case .waiting(_, let total, _, _):
            return total > 0
        case .paused, .fresh, .inProgress, .donePending, .doneLocal, .downloading, .counting:
            return true
        case .uncounted, .gone, .picking:
            return false
        }
    }
}

/// What a download waits for, in the panel's and the ribbon's words.
extension ResumePolicy.Wait {
    /// "Waiting for network", "Waiting for your server", "Waiting for Wi-Fi".
    var title: String {
        switch self {
        case .network: return "Waiting for network"
        case .server: return "Waiting for your server"
        case .wifi: return "Waiting for Wi-Fi"
        }
    }

    /// The promise under it.
    var resumes: String {
        switch self {
        case .network: return "Resumes on its own."
        case .server: return "Resumes on its own when your server answers."
        case .wifi: return "Resumes on its own on Wi-Fi."
        }
    }

    /// "when the network is back": the moment something that waits goes on its own.
    var when: String {
        switch self {
        case .network: return "when the network is back"
        case .server: return "when your server answers"
        case .wifi: return "on Wi-Fi"
        }
    }

    /// "wait for the network": what changes do while they cannot go.
    var changesWait: String {
        switch self {
        case .network: return "wait for the network"
        case .server: return "wait for your server"
        case .wifi: return "wait for Wi-Fi"
        }
    }
}

extension Optional where Wrapped == ResumePolicy.Wait {
    /// Nothing can reach the server: a verb that needs it says "when online". Wi-Fi only is
    /// different: the verb works, the previews just wait for Wi-Fi.
    var needsNetwork: Bool {
        self == .network || self == .server
    }
}

extension String {
    /// "Waiting for network" inside a sentence: "88 of 288 here · waiting for network".
    var lowercasedFirst: String {
        guard let first else { return self }
        return first.lowercased() + dropFirst()
    }
}

enum Plural {
    static func photos(_ n: Int) -> String { "\(n) photo\(n == 1 ? "" : "s")" }
    static func hearts(_ n: Int) -> String { "\(n) heart\(n == 1 ? "" : "s")" }
    static func verdicts(_ n: Int) -> String { "\(n) verdict\(n == 1 ? "" : "s")" }
    /// A pending Verdict as the user reads it: a heart set or removed that Immich has not got yet.
    static func changes(_ n: Int) -> String { "\(n) change\(n == 1 ? "" : "s")" }
    static func previews(_ n: Int) -> String { "\(n) preview\(n == 1 ? "" : "s")" }
}

/// The calm white card under the ribbon: serif month name, one sentence, one primary verb.
/// The calm white card under the ribbon: serif month name with its hearts, one sentence, one
/// primary verb.
struct MonthPanel: View {
    let month: MonthKey
    let state: MonthPanelState
    var wifiOnly = true
    /// "Tidy up on its own": a push that waits takes the previews with it.
    var autoRemove = true
    var failedCount = 0
    var busy = false
    var dimmed = false
    var showsGrid = true

    var onPrimary: () -> Void
    /// Part way through: culling from the month's first photo instead of where it was left.
    var onStartOver: (() -> Void)? = nil
    var onGrid: () -> Void
    var onPause: () -> Void
    var onClearPicks: () -> Void = {}
    var onDiscard: () -> Void
    var onRecheck: () -> Void
    var onRecount: () -> Void
    /// "Mark as done" was used on this month: the menu offers "Reopen month" instead.
    var markedDone = false
    var onMarkDone: () -> Void = {}
    var onReopen: () -> Void = {}
    @State private var confirmingMarkDone = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var onRetryFailed: () -> Void
    var onOpenStorage: () -> Void
    var onOpenConflicts: () -> Void
    var onOpenLog: () -> Void
    var onSyncToPhotos: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // One row while the month, its hearts and the menu fit side by side; otherwise the
            // month takes the whole width and the hearts and the menu move under it, or
            // "October" breaks into syllables (a narrow iPad sidebar, accessibility sizes).
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    title
                    Spacer(minLength: 4)
                    hearts
                    moreMenu
                }
                VStack(alignment: .leading, spacing: 6) {
                    title
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        hearts
                        Spacer(minLength: 4)
                        moreMenu
                    }
                }
            }

            sentence
                .padding(.top, 10)

            if let track = state.track {
                Track(hearted: track.hearted, seen: track.seen)
                    .padding(.top, 12)
            }
            if let arrival = state.arrival {
                ArrivalTrack(fraction: arrival.fraction, waiting: arrival.waiting)
                    .padding(.top, 12)
            }

            buttonRow {
                primary

                if state.showsPause {
                    Button("Pause", action: onPause)
                        .buttonStyle(SecondaryButtonStyle(fills: large))
                        .accessibilityIdentifier("home.stop")
                } else if state.showsClear {
                    Button("Clear", action: onClearPicks)
                        .buttonStyle(SecondaryButtonStyle(fills: large))
                        .accessibilityIdentifier("home.clear")
                } else if showsGrid {
                    Button("Grid", action: onGrid)
                        .buttonStyle(SecondaryButtonStyle(fills: large))
                        .disabled(!state.gridEnabled)
                        .accessibilityIdentifier("home.grid")
                }
            }
            .padding(.top, 16)

            if case .inProgress = state, let onStartOver {
                Button("Start from the beginning", action: onStartOver)
                    .buttonStyle(.plain)
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(Theme.violetInk)
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .padding(.top, 6)
                    .accessibilityIdentifier("home.fromStart")
            }

            tertiary
        }
        .panel()
        .confirmationDialog(
            "Mark \(MonthText.long(month)) as done?",
            isPresented: $confirmingMarkDone,
            titleVisibility: .visible
        ) {
            Button("Mark as done", action: onMarkDone)
                .accessibilityIdentifier("home.markDone.confirm")
        } message: {
            Text(state.markDoneMessage)
        }
        .opacity(dimmed ? 0.45 : 1)
        .animation(.easeInOut(duration: 0.2), value: state)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.panel")
    }

    private var large: Bool { dynamicTypeSize.isAccessibilitySize }

    /// The month and its year, the year on a line of its own at accessibility sizes.
    private var title: some View {
        let layout = large
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            Text(state.title ?? MonthText.name(month))
                .scaledFont(32, design: .serif)
                .foregroundStyle(Theme.ink)
            Text(state.subtitle ?? String(month.year))
                .scaledFont(14)
                .foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home.panel.title")
    }

    /// The verb and its companion side by side, or stacked when the words are too big for both.
    private var buttonRow: AnyLayout {
        large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
    }

    /// "♥ 19 on Immich" or "♥ 74 hearts", in the serif, at the end of the title row: how many
    /// favourites the month holds is the first thing worth knowing about it.
    @ViewBuilder
    private var hearts: some View {
        if let hearts = state.titleHearts {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "heart.fill")
                    .scaledFont(15, weight: .semibold)
                Text(hearts.count.formatted())
                    .scaledFont(24, design: .serif)
                Text(hearts.detail)
                    .scaledFont(12)
                    .foregroundStyle(Theme.muted)
            }
            .foregroundStyle(Theme.violetInk)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(Plural.hearts(hearts.count))\(hearts.detail == "on Immich" ? " on Immich" : "")")
            .accessibilityIdentifier("home.panel.hearts")
        }
    }

    /// The one verb this month asks for. A month that has already been culled asks for nothing,
    /// so its verb is drawn quiet rather than violet; where the next step is the network's,
    /// there is no button, just the sentence that says it happens on its own.
    @ViewBuilder
    private var primary: some View {
        switch state.primaryLook {
        case .sentence:
            HStack(spacing: 6) {
                Image(systemName: "clock")
                    .accessibilityHidden(true)
                    .scaledFont(15, weight: .medium)
                Text(state.primaryTitle)
                    .scaledFont(14, weight: .medium)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, minHeight: Theme.buttonHeight, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("home.primary.waiting")
        case .quiet:
            Button(action: onPrimary) {
                Text(state.primaryTitle).frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(!state.primaryEnabled || (busy && state.primaryIsJob))
            .accessibilityIdentifier("home.primary")
        case .filled:
            Button(state.primaryTitle, action: onPrimary)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!state.primaryEnabled || (busy && state.primaryIsJob))
                .accessibilityIdentifier("home.primary")
        }
    }

    /// Photos and what else the month counts as glyphs and numbers, then whatever is left to
    /// say in words. The whole thing reads as the one sentence for VoiceOver and the tests.
    private var sentence: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !state.stats.isEmpty {
                StatRow(stats: state.stats)
            }
            if let tail = state.tail {
                Text(tail)
                    .scaledFont(14)
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.sentence)
        .accessibilityIdentifier("home.panel.sentence")
    }

    /// The glyph row, wrapping when a month has more to count than one line holds, down to one
    /// count a line.
    private struct StatRow: View {
        let stats: [MonthPanelState.Stat]

        var body: some View {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { items }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 14) { ForEach(stats.prefix(2)) { item($0) } }
                    HStack(spacing: 14) { ForEach(stats.dropFirst(2)) { item($0) } }
                }
                // Accessibility sizes: one count to a line, the last that always fits.
                VStack(alignment: .leading, spacing: 6) { items }
            }
        }

        private var items: some View {
            ForEach(stats) { item($0) }
        }

        private func item(_ stat: MonthPanelState.Stat) -> some View {
            HStack(spacing: 4) {
                Image(systemName: stat.symbol)
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(colour(stat.tint))
                Text(stat.value)
                    .scaledFont(14, weight: .semibold)
                    .foregroundStyle(stat.tint == .violet ? Theme.violetInk : Theme.ink)
                if let detail = stat.detail {
                    Text(detail)
                        .scaledFont(13)
                        .foregroundStyle(Theme.muted)
                }
            }
            .fixedSize()
        }

        private func colour(_ tint: MonthPanelState.Stat.Tint) -> Color {
            switch tint {
            case .ink: return Theme.ink
            case .violet: return Theme.violet
            case .muted: return Theme.muted
            }
        }
    }

    /// The quiet line under the buttons: what letting go costs, what it keeps, what happens on
    /// its own, or where to look.
    @ViewBuilder
    private var tertiary: some View {
        if let text = state.tertiary(wifiOnly: wifiOnly, autoRemove: autoRemove) {
            Text(text)
                .scaledFont(13)
                .foregroundStyle(Theme.muted)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
                .accessibilityIdentifier("home.panel.tertiary")
        }
    }

    private var moreMenu: some View {
        Menu {
            if markedDone {
                Button("Reopen month", action: onReopen)
                    .accessibilityIdentifier("home.reopen")
            } else if state.canMarkDone {
                Button("Mark as done") { confirmingMarkDone = true }
                    .accessibilityIdentifier("home.markDone")
            }
            Button("Re-check this month", action: onRecheck)
                .accessibilityIdentifier("home.recheck")
            Button("Re-count the months", action: onRecount)
                .accessibilityIdentifier("home.recount")
            if let onSyncToPhotos {
                Button("Sync hearts to Apple Photos", action: onSyncToPhotos)
                    .accessibilityIdentifier("home.syncToPhotos")
            }
            Button(state.previewsGone ? "Previews already removed" : "Remove previews", role: .destructive, action: onDiscard)
                .disabled(!state.gridEnabled)
                .accessibilityIdentifier("home.discard")
            if failedCount > 0 {
                Button("Retry \(failedCount) failed", action: onRetryFailed)
                    .accessibilityIdentifier("home.retryFailed")
            }
            Button("Open storage", action: onOpenStorage)
                .accessibilityIdentifier("home.openStorage")
            Button("Open conflicts", action: onOpenConflicts)
                .accessibilityIdentifier("home.openConflicts")
            Button("Open log", action: onOpenLog)
                .accessibilityIdentifier("home.openLog")
        } label: {
            Image(systemName: "ellipsis")
                .scaledFont(15, weight: .semibold)
                .foregroundStyle(Theme.muted)
                .frame(width: 36, height: 32)
                .contentShape(Rectangle())
        }
        .disabled(busy)
        .accessibilityLabel("More")
        .accessibilityIdentifier("home.more")
    }

    /// Hearts first, looked-at next, the rest paper: the same stacking as the ribbon column.
    private struct Track: View {
        let hearted: Double
        let seen: Double

        var body: some View {
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    Rectangle().fill(Theme.violet)
                        .frame(width: geometry.size.width * hearted)
                    Rectangle().fill(Theme.paleViolet)
                        .frame(width: geometry.size.width * seen)
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 6)
            .background(Theme.paper)
            .clipShape(Capsule())
        }
    }

    /// What has arrived of a month on its way: violet while it comes down, grey and still while
    /// it waits for the network.
    private struct ArrivalTrack: View {
        let fraction: Double
        let waiting: Bool

        var body: some View {
            GeometryReader { geometry in
                Capsule()
                    .fill(waiting ? Theme.quiet : Theme.violet)
                    .frame(width: max(6, geometry.size.width * min(1, fraction)))
                    .animation(.easeOut(duration: 0.5), value: fraction)
            }
            .frame(height: 6)
            .background(Theme.paper)
            .clipShape(Capsule())
            .accessibilityHidden(true)
        }
    }
}
