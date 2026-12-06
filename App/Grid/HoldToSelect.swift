import SwiftUI
import UIKit

/// The touch handling a photo grid shares, put on the grid's own UIKit scroll view:
///
/// - **Hold, then slide** to select. SwiftUI long presses on every cell kept the scroll view from
///   scrolling, and their release also counted as a tap. UIKit's long press fails by itself as
///   soon as the finger moves before the hold is long enough, so a swipe is still a scroll; once
///   it has fired it owns the touch, so the slide selects instead of scrolling, and the touch
///   never reaches the cell as a tap.
/// - **Slide to an edge** while selecting and the grid scrolls on its own, faster the closer the
///   finger is to the edge, the way Photos does it.
/// - **Pinch** (optional) to change how many columns there are.
///
/// Put it behind the grid's content: locations come back in that content's coordinates.
struct HoldToSelect: UIViewRepresentable {
    var onBegan: (CGPoint) -> Void
    var onChanged: (CGPoint) -> Void
    var onEnded: () -> Void
    /// Pinching: +1 when the fingers spread far enough for bigger photos, -1 for smaller ones.
    var onPinchStep: ((Int) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        marker.coordinator = context.coordinator
        context.coordinator.parent = self
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attach(to: marker)
    }

    static func dismantleUIView(_ marker: Marker, coordinator: Coordinator) {
        coordinator.detach()
    }

    /// An empty view whose only job is to find the scroll view it sits in.
    final class Marker: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.attach(to: self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: HoldToSelect?
        private weak var marker: UIView?
        private weak var scrollView: UIScrollView?
        private var edgeScroll: CADisplayLink?
        private var pinchBase: CGFloat = 1

        /// How close to the top or bottom the finger has to be before the grid scrolls.
        private let edgeBand: CGFloat = 80
        /// Points per frame at the very edge.
        private let edgeSpeed: CGFloat = 14

        private lazy var hold: UILongPressGestureRecognizer = {
            let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
            recognizer.minimumPressDuration = 0.35
            return recognizer
        }()

        private lazy var pinch: UIPinchGestureRecognizer = {
            let recognizer = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
            recognizer.delegate = self
            return recognizer
        }()

        func attach(to marker: UIView) {
            self.marker = marker
            var view = marker.superview
            while let current = view, !(current is UIScrollView) { view = current.superview }
            guard let found = view as? UIScrollView, found !== scrollView else { return }
            detach()
            found.addGestureRecognizer(hold)
            found.addGestureRecognizer(pinch)
            scrollView = found
        }

        func detach() {
            stopEdgeScroll()
            scrollView?.removeGestureRecognizer(hold)
            scrollView?.removeGestureRecognizer(pinch)
            scrollView = nil
        }

        // MARK: Hold

        @objc private func handleHold(_ recognizer: UILongPressGestureRecognizer) {
            guard let marker, let parent else { return }
            switch recognizer.state {
            case .began:
                parent.onBegan(recognizer.location(in: marker))
            case .changed:
                parent.onChanged(recognizer.location(in: marker))
                updateEdgeScroll()
            case .ended, .cancelled, .failed:
                stopEdgeScroll()
                parent.onEnded()
            default:
                break
            }
        }

        /// How fast to scroll for where the finger is now: negative up, positive down, 0 inside.
        private func edgeVelocity() -> CGFloat {
            guard let scrollView else { return 0 }
            let inset = scrollView.adjustedContentInset
            let y = hold.location(in: scrollView).y - scrollView.contentOffset.y
            let top = inset.top + edgeBand
            let bottom = scrollView.bounds.height - inset.bottom - edgeBand
            if y < top { return -edgeSpeed * min(1, (top - y) / edgeBand) }
            if y > bottom { return edgeSpeed * min(1, (y - bottom) / edgeBand) }
            return 0
        }

        private func updateEdgeScroll() {
            if edgeVelocity() == 0 {
                stopEdgeScroll()
            } else if edgeScroll == nil {
                let link = CADisplayLink(target: self, selector: #selector(stepEdgeScroll))
                link.add(to: .main, forMode: .common)
                edgeScroll = link
            }
        }

        @objc private func stepEdgeScroll() {
            guard let scrollView, let marker, let parent else { return stopEdgeScroll() }
            let velocity = edgeVelocity()
            guard velocity != 0 else { return stopEdgeScroll() }
            let inset = scrollView.adjustedContentInset
            let minY = -inset.top
            let maxY = max(minY, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
            let next = min(max(scrollView.contentOffset.y + velocity, minY), maxY)
            guard next != scrollView.contentOffset.y else { return }
            scrollView.contentOffset.y = next
            // The finger has not moved, but the photos under it have.
            parent.onChanged(hold.location(in: marker))
        }

        private func stopEdgeScroll() {
            edgeScroll?.invalidate()
            edgeScroll = nil
        }

        // MARK: Pinch

        @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
            guard let onPinchStep = parent?.onPinchStep else { return }
            switch recognizer.state {
            case .began:
                pinchBase = 1
            case .changed:
                // A step each time the fingers spread or close by a quarter, so one long pinch
                // can walk through several column counts, like Photos.
                if recognizer.scale > pinchBase * 1.25 {
                    pinchBase = recognizer.scale
                    onPinchStep(1)
                } else if recognizer.scale < pinchBase * 0.8 {
                    pinchBase = recognizer.scale
                    onPinchStep(-1)
                }
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            gestureRecognizer !== pinch || parent?.onPinchStep != nil
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
