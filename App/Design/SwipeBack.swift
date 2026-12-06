import SwiftUI
import UIKit

extension View {
    /// Keeps the edge swipe back on a pushed screen that draws its own back button (the Grid's
    /// "Months"). UIKit switches the swipe off as soon as the system back button is hidden.
    ///
    /// Scoped to the one navigation controller this screen is in, and only while it is on screen:
    /// the controller's own delegate is put back when the screen goes, and the swipe never starts
    /// while a push or pop is still animating, which is the classic way to freeze a stack.
    func keepsSwipeBack() -> some View {
        background(SwipeBackEnabler().frame(width: 0, height: 0))
    }
}

private struct SwipeBackEnabler: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.coordinator = context.coordinator
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {}

    static func dismantleUIView(_ probe: Probe, coordinator: Coordinator) {
        coordinator.release()
    }

    /// Finds its navigation controller through the responder chain once it is in a window.
    final class Probe: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else {
                coordinator?.release()
                return
            }
            var responder: UIResponder? = self
            while let current = responder, !(current is UIViewController) { responder = current.next }
            if let navigation = (responder as? UIViewController)?.navigationController {
                coordinator?.take(navigation)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var navigation: UINavigationController?
        private weak var originalDelegate: UIGestureRecognizerDelegate?

        func take(_ navigation: UINavigationController) {
            guard self.navigation !== navigation, let pop = navigation.interactivePopGestureRecognizer else { return }
            release()
            self.navigation = navigation
            originalDelegate = pop.delegate
            pop.delegate = self
        }

        func release() {
            if let pop = navigation?.interactivePopGestureRecognizer, pop.delegate === self {
                pop.delegate = originalDelegate
            }
            navigation = nil
            originalDelegate = nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let navigation else { return false }
            return navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil
        }
    }
}
