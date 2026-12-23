import SwiftUI
import UIKit

/// Listens to the finger sliding on the remote's touch surface (left or right only).
/// Invisible: the recognizer sits on the window, because touches go to whatever has the focus.
struct RemoteSwipeReader: UIViewRepresentable {
    let isActive: Bool
    /// A horizontal slide has started (not a tap, not an up/down slide).
    let onBegan: () -> Void
    /// Distance since the last call, and speed (both in screen widths, per second for the speed).
    let onMoved: (_ distance: Double, _ speed: Double) -> Void
    let onEnded: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WindowView {
        let view = WindowView()
        view.isUserInteractionEnabled = false
        view.pan = context.coordinator.makeRecognizer()
        return view
    }

    func updateUIView(_ uiView: WindowView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onBegan = onBegan
        coordinator.onMoved = onMoved
        coordinator.onEnded = onEnded
        if let pan = uiView.pan, pan.isEnabled != isActive {
            // Later: switching it off in the middle of a slide calls back at once, inside this view update.
            DispatchQueue.main.async { pan.isEnabled = isActive }
        }
    }

    static func dismantleUIView(_ uiView: WindowView, coordinator: Coordinator) {
        uiView.detach()
    }

    /// Puts the recognizer on the window this view is in, and takes it away with the view.
    final class WindowView: UIView {
        var pan: UIPanGestureRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            if let window, let pan { window.addGestureRecognizer(pan) }
        }

        func detach() {
            if let pan { pan.view?.removeGestureRecognizer(pan) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private enum Slide { case undecided, horizontal, ignored }

        var onBegan: () -> Void = {}
        var onMoved: (Double, Double) -> Void = { _, _ in }
        var onEnded: () -> Void = {}
        private var slide = Slide.undecided
        private var lastX: CGFloat = 0

        /// A finger that only rests or clicks moves less than this.
        private static let deadZone: CGFloat = 50

        func makeRecognizer() -> UIPanGestureRecognizer {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
            pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            pan.cancelsTouchesInView = false
            pan.delegate = self
            pan.isEnabled = false
            return pan
        }

        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            let width = max(view.bounds.width, 1)
            let moved = pan.translation(in: view)
            switch pan.state {
            case .began, .changed:
                if pan.state == .began { slide = .undecided }
                if slide == .undecided {
                    guard max(abs(moved.x), abs(moved.y)) >= Self.deadZone else { return }
                    guard abs(moved.x) > abs(moved.y) * 1.5 else {
                        slide = .ignored
                        return
                    }
                    slide = .horizontal
                    lastX = moved.x
                    onBegan()
                    return
                }
                guard slide == .horizontal else { return }
                let distance = moved.x - lastX
                lastX = moved.x
                onMoved(Double(distance / width), Double(abs(pan.velocity(in: view).x) / width))
            case .ended, .cancelled, .failed:
                if slide == .horizontal { onEnded() }
                slide = .undecided
            default:
                break
            }
        }

        // The focus engine keeps receiving the same touches.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// How far a slide goes in the film: slow = precise, fast = big steps.
enum SwipeSeek {
    static func milliseconds(distance: Double, speed: Double, lengthMs: Int32) -> Double {
        let length = Double(lengthMs)
        // What one full slide across the remote covers, very slowly and very fast.
        let slow = min(max(length * 0.04, 60_000), 300_000)
        let fast = max(length * 0.4, slow)
        let quickness = min(max((speed - 0.3) / 2.2, 0), 1)
        return distance * (slow + (fast - slow) * quickness * quickness)
    }
}
