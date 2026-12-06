import CoreGraphics

/// Visible button rails on both edges; a tap on the photo itself toggles the heart.
/// Ticket 08 draws the overlay; the mapping lives here so both are testable.
struct RailsMethod: CullingMethod {
    let kind = CullingMethodKind.rails

    func action(for input: CullingInput, context: CullingContext) -> CullingAction? {
        switch input {
        case .rail(let button):
            switch button {
            case .favouriteAndNext: return .favouriteAndNext
            case .toggleFavourite: return .toggleFavourite
            case .next: return .next
            case .back: return .back
            case .flagForDeletion: return context.allowsDeletion ? .flagForDeletionAndNext : nil
            }
        case .tap:
            guard !context.zoomed else { return nil }
            return .favouriteAndNext
        default:
            return commonAction(for: input, context: context)
        }
    }
}
