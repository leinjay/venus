import SwiftUI
import UIKit

struct SwipeRowTouchSurface: UIViewRepresentable {
    var isRevealed = false
    var onTap: () -> Void
    var onSwipeChanged: ((CGFloat) -> Void)?
    var onSwipeFinished: ((CGFloat?) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(surface: self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let coordinator = context.coordinator
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = coordinator
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped))
        tap.delegate = coordinator
        tap.require(toFail: pan)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.surface = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var surface: SwipeRowTouchSurface

        init(surface: SwipeRowTouchSurface) { self.surface = surface }

        @objc func tapped() { surface.onTap() }

        @objc func panned(_ recognizer: UIPanGestureRecognizer) {
            let translation = recognizer.translation(in: recognizer.view?.window).x
            switch recognizer.state {
            case .began, .changed: surface.onSwipeChanged?(translation)
            case .ended: surface.onSwipeFinished?(translation)
            case .cancelled, .failed: surface.onSwipeFinished?(nil)
            default: break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard surface.onSwipeChanged != nil, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let movement = pan.translation(in: pan.view?.window)
            return abs(movement.x) > abs(movement.y) && (movement.x < 0 || surface.isRevealed)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // A tap-only row rejects taps on any drag while the parent scrolls or switches pages.
            surface.onSwipeChanged == nil && gestureRecognizer is UIPanGestureRecognizer
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            // Give the card pan first refusal. A vertical drag fails its direction check and goes to the scroll view.
            surface.onSwipeChanged != nil && gestureRecognizer is UIPanGestureRecognizer && isEnclosingScrollPan(other, for: gestureRecognizer)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            gestureRecognizer is UITapGestureRecognizer && isEnclosingScrollPan(other, for: gestureRecognizer)
        }

        private func isEnclosingScrollPan(_ other: UIGestureRecognizer, for gesture: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView else { return false }
            return other === scroll.panGestureRecognizer && gesture.view?.isDescendant(of: scroll) == true
        }
    }
}

struct ScrollTapButtonStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                SwipeRowTouchSurface(onTap: configuration.trigger)
                    .accessibilityHidden(true)
            }
            .allowsHitTesting(enabled)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if enabled { configuration.trigger() } }
    }
}
