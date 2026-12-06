import SwiftUI

/// Hold-to-select for the smaller photo grids (To delete, Screenshots), working the way the main
/// Grid does: hold a photo to select it, keep holding and slide to take in more, tap to add or
/// remove one while selecting. Emptying the selection ends it.
@MainActor
@Observable
final class PhotoSelection {
    private(set) var ids: Set<String> = []
    /// A hold is in progress or just ended: the lift that ends it is not a tap.
    private(set) var holding = false
    private var drag: DragSelection?
    /// Counts holds, so the delayed reset of one hold cannot cut short the next.
    private var holdNumber = 0

    var isSelecting: Bool { !ids.isEmpty }
    var count: Int { ids.count }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    func begin(at id: String, order: [String]) {
        holdNumber += 1
        holding = true
        let drag = DragSelection(anchorId: id, order: order, selected: ids)
        self.drag = drag
        ids = drag.selection(over: id, order: order)
    }

    func extend(over id: String?, order: [String]) {
        guard let drag, let id else { return }
        let next = drag.selection(over: id, order: order)
        if next != ids { ids = next }
    }

    func end() {
        drag = nil
        let ended = holdNumber
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            if self.holdNumber == ended { self.holding = false }
        }
    }

    func toggle(_ id: String) {
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
    }

    func clear() { ids.removeAll() }

    /// Drops ids the grid no longer shows, after a reload.
    func keep(only order: [String]) {
        let visible = Set(order)
        if !ids.isSubset(of: visible) { ids.formIntersection(visible) }
    }
}

extension View {
    /// On a cell: report where it is, so a slide knows which photo the finger is over.
    /// A cell that goes away takes its frame with it.
    func selectionFrame(_ id: String, in space: String, into frames: Binding<[String: CGRect]>) -> some View {
        onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(space))
        } action: { frame in
            frames.wrappedValue[id] = frame
        }
        .onDisappear { frames.wrappedValue[id] = nil }
    }

    /// On the grid itself (inside its ScrollView): hold, slide and edge scrolling.
    func holdToSelect(
        _ selection: PhotoSelection,
        order: [String],
        frames: [String: CGRect],
        space: String
    ) -> some View {
        let photoId: (CGPoint) -> String? = { point in PhotoHit.id(at: point, frames: frames, order: order) }
        return background {
            HoldToSelect(
                onBegan: { point in
                    guard let id = photoId(point) else { return }
                    selection.begin(at: id, order: order)
                },
                onChanged: { point in selection.extend(over: photoId(point), order: order) },
                onEnded: { selection.end() }
            )
        }
        .coordinateSpace(.named(space))
        .sensoryFeedback(.selection, trigger: selection.count)
        .onChange(of: order) { _, order in
            selection.keep(only: order)
        }
    }
}

/// The tick in the corner of a selected photo, the same one the main Grid draws.
struct SelectionMark: View {
    let selected: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(selected ? Theme.violet : .black.opacity(0.25))
            Circle()
                .strokeBorder(.white, lineWidth: 1.5)
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 22, height: 22)
        .padding(6)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
