import Foundation

/// One photo as the culling reducer sees it: an id, the server's flag, and the user's Verdict.
/// Nothing else can affect a decision, which is what makes the reducer a table.
struct CullPhoto: Sendable, Equatable, Identifiable {
    var id: String
    var serverFavourite: Bool
    var verdict: VerdictValue?
    /// Local mode only: photo is queued for deletion (mutually exclusive with favourite).
    var flaggedForDeletion: Bool = false

    /// The one rule: flagging for deletion clears favourite status; otherwise a Verdict beats the
    /// origin library's flag.
    var isFavourite: Bool {
        guard !flaggedForDeletion else { return false }
        return verdict.map { $0 == .favourite } ?? serverFavourite
    }

    init(
        id: String,
        serverFavourite: Bool,
        verdict: VerdictValue? = nil,
        flaggedForDeletion: Bool = false
    ) {
        self.id = id
        self.serverFavourite = serverFavourite
        self.verdict = verdict
        self.flaggedForDeletion = flaggedForDeletion
    }

    init(_ row: PhotoRow) {
        self.id = row.id
        self.serverFavourite = row.serverFavorite
        self.verdict = row.verdictValue
        self.flaggedForDeletion = row.flaggedForDeletion
    }
}

/// Every culling method emits these and nothing else.
enum CullingAction: Sendable, Equatable {
    case next
    case favouriteAndNext
    /// Local mode only: flag the current photo for deletion and move on.
    case flagForDeletionAndNext
    /// Local mode only: flag or unflag the current photo for deletion without advancing.
    case toggleFlagForDeletion
    case undo
    case back
    /// Fix the current photo's flag where it stands, without moving: the accidental heart, and
    /// the deliberate un-favourite of something the server already holds.
    case toggleFavourite
    case setZoom(Bool)
    case dismissEndCard
    /// A dot of the trail was tapped: straight back to that photo, deciding nothing on the way,
    /// so a heart set by accident a few photos ago is one tap from being taken back.
    case jumpBack(to: String)
}

/// What the undo stack remembers. `favouriteSet` and `deletionChanged` keep whatever the photo
/// carried before, so undo restores the exact prior state.
enum UndoEntry: Sendable, Equatable {
    case advance
    case favouriteSet(String, previous: VerdictValue? = nil, previousFlagged: Bool = false)
    case deletionChanged(String, previousFlagged: Bool, previousVerdict: VerdictValue? = nil)
}

/// Side effects the Session carries out: writing Verdicts, marking reviewed, flashing, buzzing.
enum CullEffect: Sendable, Equatable {
    case setVerdict(id: String, value: VerdictValue)
    /// Take a decision back by hand: the photo goes back to the server's own flag.
    case clearVerdict(id: String)
    /// Undo this Session's last decision on the photo: whatever it carried before comes back.
    case undoVerdict(id: String)
    /// Local mode only: update whether the photo is staged for deletion.
    case setFlaggedForDeletion(id: String, flagged: Bool)
    case markReviewed(id: String)
    /// Say plainly what just happened to the photo on screen.
    case confirm(Confirmation)
    case haptic(Haptic)
    case reachedEnd

    enum Confirmation: Sendable, Equatable {
        /// A new favourite.
        case favourited
        /// It was already a favourite; nothing was written.
        case alreadyFavourite
        /// A deliberate un-favourite.
        case unfavourited
        /// A decision taken back; the server's own flag stands again.
        case restored
        /// Local mode: marked for deletion in the review bin.
        case flaggedForDeletion
        /// Local mode: removed from the deletion review bin.
        case unflaggedForDeletion
    }

    enum Haptic: Sendable, Equatable {
        /// A keeper.
        case success
        /// You cannot go further back.
        case bump
        /// A deliberate un-favourite.
        case warning
    }
}

struct CullState: Sendable, Equatable {
    var photos: [CullPhoto]
    var cursor: Int
    var undo: [UndoEntry]
    var zoomed: Bool
    /// Shown after `next` on the last photo.
    var atEnd: Bool

    init(photos: [CullPhoto], cursor: Int = 0, undo: [UndoEntry] = [], zoomed: Bool = false, atEnd: Bool = false) {
        self.photos = photos
        self.cursor = min(max(cursor, 0), max(photos.count - 1, 0))
        self.undo = undo
        self.zoomed = zoomed
        self.atEnd = atEnd
    }

    var current: CullPhoto? {
        photos.indices.contains(cursor) ? photos[cursor] : nil
    }

    var isLast: Bool { cursor >= photos.count - 1 }
    var isFirst: Bool { cursor == 0 }
    var favouriteCount: Int { photos.count(where: \.isFavourite) }
    var deletionCount: Int { photos.count(where: \.flaggedForDeletion) }
    var position: String { "\(min(cursor + 1, photos.count)) / \(photos.count)" }

    /// The last `limit` photos you passed, newest first — the optional verdict trail. Each one
    /// carries its own state, so an accidental favourite is visible without stepping back.
    func trail(limit: Int = 6) -> [CullPhoto] {
        guard cursor > 0, !photos.isEmpty else { return [] }
        let lower = max(0, cursor - limit)
        return photos[lower..<min(cursor, photos.count)].reversed()
    }

    /// Photos that arrived while the Session ran, each put in its place in `fresh`, the month's
    /// order as the database has it now. Nothing already in the Session moves relative to the
    /// rest or loses the decision this Session made about it, and the cursor stays on the photo
    /// it was on. Returns how many came in.
    @discardableResult
    mutating func absorb(_ fresh: [CullPhoto]) -> Int {
        let known = Set(photos.map(\.id))
        guard fresh.contains(where: { !known.contains($0.id) }) else { return 0 }
        let currentId = current?.id
        var merged = photos
        var added = 0
        // Each newcomer goes right after the last photo the Session already had that comes
        // before it in the fresh order, or at the very start when none does.
        var insertAt = 0
        for photo in fresh {
            if known.contains(photo.id) {
                insertAt = merged.firstIndex { $0.id == photo.id }.map { $0 + 1 } ?? insertAt
            } else if !merged.contains(where: { $0.id == photo.id }) {
                merged.insert(photo, at: insertAt)
                insertAt += 1
                added += 1
            }
        }
        photos = merged
        if let currentId, let index = photos.firstIndex(where: { $0.id == currentId }) {
            cursor = index
        }
        return added
    }
}

/// The culling reducer, straight from the logic prototype.
///
/// Two rules carry the whole safety story: `undo` only ever clears a Verdict *this Session set*,
/// so an old server favourite can never be cleared by a thumb tap, and un-favouriting a server
/// favourite needs its own deliberate action — `toggleFavourite`, which never advances and is
/// never reached by the zone you are tapping to move through the month.
enum CullReducer {

    static func reduce(_ state: inout CullState, _ action: CullingAction) -> [CullEffect] {
        guard !state.photos.isEmpty else { return [] }

        switch action {
        case .setZoom(let zoomed):
            state.zoomed = zoomed
            return []

        case .dismissEndCard:
            state.atEnd = false
            return []

        case .next:
            guard let current = state.current else { return [] }
            guard !state.isLast else {
                state.atEnd = true
                return [.markReviewed(id: current.id), .reachedEnd]
            }
            state.undo.append(.advance)
            state.cursor += 1
            return [.markReviewed(id: current.id)]

        case .favouriteAndNext:
            guard let current = state.current else { return [] }
            var effects: [CullEffect] = [.markReviewed(id: current.id)]

            if current.isFavourite {
                // Already a favourite — flash and move on. The server value is untouched.
                effects.append(contentsOf: [.confirm(.alreadyFavourite), .haptic(.success)])
                state.undo.append(.advance)
            } else if current.flaggedForDeletion {
                // Favouriting and flagging for deletion are mutually exclusive: unflag first.
                state.photos[state.cursor].flaggedForDeletion = false
                effects.append(.setFlaggedForDeletion(id: current.id, flagged: false))
                if current.serverFavourite && current.verdict == nil {
                    state.undo.append(.deletionChanged(current.id, previousFlagged: true, previousVerdict: nil))
                    effects.append(contentsOf: [.confirm(.favourited), .haptic(.success)])
                } else {
                    state.photos[state.cursor].verdict = .favourite
                    state.undo.append(.favouriteSet(current.id, previous: current.verdict, previousFlagged: true))
                    effects.append(contentsOf: [
                        .setVerdict(id: current.id, value: .favourite),
                        .confirm(.favourited),
                        .haptic(.success),
                    ])
                }
            } else {
                state.photos[state.cursor].verdict = .favourite
                state.undo.append(.favouriteSet(current.id, previous: current.verdict))
                effects.append(contentsOf: [
                    .setVerdict(id: current.id, value: .favourite),
                    .confirm(.favourited),
                    .haptic(.success),
                ])
            }

            if state.isLast {
                state.atEnd = true
                effects.append(.reachedEnd)
            } else {
                state.cursor += 1
            }
            return effects

        case .flagForDeletionAndNext:
            guard let current = state.current else { return [] }
            var effects: [CullEffect] = [.markReviewed(id: current.id)]

            if current.flaggedForDeletion {
                effects.append(contentsOf: [.confirm(.flaggedForDeletion), .haptic(.warning)])
                state.undo.append(.advance)
            } else {
                let previousVerdict = current.verdict
                state.photos[state.cursor].flaggedForDeletion = true
                if current.verdict == .favourite {
                    state.photos[state.cursor].verdict = nil
                    effects.append(.clearVerdict(id: current.id))
                }
                state.undo.append(.deletionChanged(current.id, previousFlagged: false, previousVerdict: previousVerdict))
                effects.append(contentsOf: [
                    .setFlaggedForDeletion(id: current.id, flagged: true),
                    .confirm(.flaggedForDeletion),
                    .haptic(.warning),
                ])
            }

            if state.isLast {
                state.atEnd = true
                effects.append(.reachedEnd)
            } else {
                state.cursor += 1
            }
            return effects

        case .toggleFlagForDeletion:
            guard let current = state.current else { return [] }
            if current.flaggedForDeletion {
                state.photos[state.cursor].flaggedForDeletion = false
                state.undo = state.undo.map {
                    if case .deletionChanged(current.id, _, _) = $0 { return .advance }
                    return $0
                }
                return [
                    .setFlaggedForDeletion(id: current.id, flagged: false),
                    .confirm(.unflaggedForDeletion),
                    .haptic(.success),
                ]
            } else {
                state.photos[state.cursor].flaggedForDeletion = true
                var effects: [CullEffect] = []
                if current.verdict == .favourite {
                    state.photos[state.cursor].verdict = nil
                    state.undo = state.undo.map {
                        if case .favouriteSet(current.id, _, _) = $0 { return .advance }
                        return $0
                    }
                    effects.append(.clearVerdict(id: current.id))
                }
                effects.append(contentsOf: [
                    .setFlaggedForDeletion(id: current.id, flagged: true),
                    .markReviewed(id: current.id),
                    .confirm(.flaggedForDeletion),
                    .haptic(.warning),
                ])
                return effects
            }

        case .undo:
            guard let last = state.undo.popLast() else {
                return [.haptic(.bump)]
            }
            var effects: [CullEffect] = []
            switch last {
            case .advance:
                break
            case .favouriteSet(let id, let previous, let previousFlagged):
                if let index = state.photos.firstIndex(where: { $0.id == id }) {
                    // Never touches serverFavorite: only the Verdict this Session wrote goes, and
                    // the one it replaced, if any, comes back.
                    state.photos[index].verdict = previous
                    effects.append(.undoVerdict(id: id))
                    if previousFlagged {
                        state.photos[index].flaggedForDeletion = true
                        effects.append(.setFlaggedForDeletion(id: id, flagged: true))
                    }
                }
            case .deletionChanged(let id, let previousFlagged, let previousVerdict):
                if let index = state.photos.firstIndex(where: { $0.id == id }) {
                    state.photos[index].flaggedForDeletion = previousFlagged
                    effects.append(.setFlaggedForDeletion(id: id, flagged: previousFlagged))
                    if state.photos[index].verdict != previousVerdict {
                        state.photos[index].verdict = previousVerdict
                        if let previousVerdict {
                            effects.append(.setVerdict(id: id, value: previousVerdict))
                        } else {
                            effects.append(.clearVerdict(id: id))
                        }
                    }
                }
            }
            if state.cursor > 0 {
                state.cursor -= 1
            }
            state.atEnd = false
            return effects

        case .back:
            state.atEnd = false
            guard state.cursor > 0 else { return [.haptic(.bump)] }
            state.cursor -= 1
            state.undo.append(.advance)
            return []

        case .jumpBack(let id):
            // Several Backs in one: each step goes on the stack the way a Back does, so undo
            // keeps stepping back from there instead of retracing the jump.
            guard let target = state.photos.firstIndex(where: { $0.id == id }), target < state.cursor else {
                return [.haptic(.bump)]
            }
            state.atEnd = false
            state.undo.append(contentsOf: repeatElement(.advance, count: state.cursor - target))
            state.cursor = target
            return []

        case .toggleFavourite:
            guard let current = state.current else { return [] }
            if current.flaggedForDeletion {
                // Favouriting and flagging for deletion are mutually exclusive: clear deletion first.
                state.photos[state.cursor].flaggedForDeletion = false
                state.undo = state.undo.map {
                    if case .deletionChanged(current.id, _, _) = $0 { return .advance }
                    return $0
                }
                if current.serverFavourite && current.verdict == nil {
                    return [
                        .setFlaggedForDeletion(id: current.id, flagged: false),
                        .confirm(.favourited),
                        .haptic(.success),
                    ]
                }
                state.photos[state.cursor].verdict = .favourite
                return [
                    .setFlaggedForDeletion(id: current.id, flagged: false),
                    .setVerdict(id: current.id, value: .favourite),
                    .markReviewed(id: current.id),
                    .confirm(.favourited),
                    .haptic(.success),
                ]
            }
            switch FavouriteToggle.outcome(
                verdict: current.verdict, serverFavourite: current.serverFavourite
            ) {
            case .clear:
                state.photos[state.cursor].verdict = nil
                // The stack entry that set it must stop clearing a Verdict that is already gone,
                // but the advance it also stood for has to survive or undo would stop stepping back.
                state.undo = state.undo.map {
                    if case .favouriteSet(current.id, _, _) = $0 { return .advance }
                    return $0
                }
                return [.clearVerdict(id: current.id), .confirm(.restored), .haptic(.success)]
            case .set(let value):
                state.photos[state.cursor].verdict = value
                return [
                    .setVerdict(id: current.id, value: value),
                    .markReviewed(id: current.id),
                    .confirm(value == .favourite ? .favourited : .unfavourited),
                    .haptic(value == .favourite ? .success : .warning),
                ]
            }
        }
    }
}
