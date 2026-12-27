import SwiftUI
import UIKit

enum SwipeArea {
    case chat, splitChat, boardTitle
}

extension View {
    @MainActor
    func workspaceSwipes(
        in area: SwipeArea,
        enabled: Bool,
        onSlide: @escaping (CGFloat) -> Void = { _ in },
        onRelease: @escaping (Bool) -> Void = { _ in },
        dismissKeyboard: @escaping () -> Void = {},
        setBoardOpen: @escaping (Bool) -> Void
    ) -> some View {
        // Give the empty welcome screen the same hit area as a transcript.
        contentShape(Rectangle())
            .gesture(WorkspacePan(area: area, enabled: enabled, onSlide: onSlide, onRelease: onRelease,
                                  dismissKeyboard: dismissKeyboard, setBoardOpen: setBoardOpen))
    }
}

/// Attached to the chat and the noninteractive part of the board header only.
/// Drawing, selecting and resizing never need to compete with this recognizer.
private struct WorkspacePan: UIGestureRecognizerRepresentable {
    let area: SwipeArea
    let enabled: Bool
    let onSlide: (CGFloat) -> Void
    let onRelease: (Bool) -> Void
    let dismissKeyboard: () -> Void
    let setBoardOpen: (Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        context.coordinator.area = area
        pan.delegate = context.coordinator
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.isEnabled = enabled
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        context.coordinator.area = area
        if pan.isEnabled != enabled { pan.isEnabled = enabled }
    }

    private func qualifies(distance: CGFloat, speed: CGFloat) -> Bool {
        // A small flick counts. A fast reversal releases the drawer back to its start.
        speed > -350 && (distance >= 88 || (distance >= 32 && speed > 550))
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let state = context.coordinator
        // The chat itself can move with the drawer. Measure in the stationary window.
        let window = pan.view?.window
        let movement = pan.translation(in: window)
        switch (state.intent, pan.state) {
        case (.history, .began), (.history, .changed):
            onSlide(max(0, movement.x))
        case (.history, .ended):
            state.intent = nil
            onRelease(qualifies(distance: movement.x, speed: pan.velocity(in: window).x))
        case (.history, .cancelled), (.history, .failed):
            state.intent = nil
            onRelease(false)
        case (.openBoard, .ended), (.closeBoard, .ended):
            let open = state.intent == .openBoard
            state.intent = nil
            let sign: CGFloat = open ? -1 : 1
            if qualifies(distance: sign * movement.x, speed: sign * pan.velocity(in: window).x) {
                setBoardOpen(open)
            }
        case (.keyboard, .began), (.keyboard, .changed), (.keyboard, .ended):
            guard movement.y >= 36 else { return }
            state.intent = nil
            dismissKeyboard()
        default:
            break
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        enum Intent { case history, openBoard, closeBoard, keyboard }
        var intent: Intent?
        var area = SwipeArea.chat
        private var startArea = SwipeArea.chat
        private var startOnLeft = false
        private var touchStart = ContinuousClock.Instant.now
        private var horizontalScroll = false
        private var scrollingDraft = false

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard gestureRecognizer.state == .possible, touch.tapCount <= 1, let window = touch.window,
                  window.bounds.insetBy(dx: 20, dy: 12).contains(touch.location(in: window))
            else { return false }

            touchStart = .now
            // Only the initial touch decides which side owns this entire drag.
            // Crossing the middle or changing direction never switches actions.
            startArea = area
            startOnLeft = touch.location(in: window).x <= window.bounds.midX
            intent = nil
            horizontalScroll = false
            scrollingDraft = false
            var view = touch.view
            while let current = view, current !== window {
                if let text = current as? UITextInput {
                    if text.markedTextRange != nil || text.selectedTextRange?.isEmpty == false { return false }
                    horizontalScroll = true
                } else if current is UIControl {
                    return false
                }
                if let scroll = current as? UIScrollView, scroll.isScrollEnabled {
                    let inset = scroll.adjustedContentInset
                    if scroll.alwaysBounceHorizontal ||
                        scroll.contentSize.width + inset.left + inset.right > scroll.bounds.width + 1 {
                        horizontalScroll = true
                    }
                    // Let a long multiline draft scroll back to its first line.
                    if scroll is UITextView, scroll.contentOffset.y + inset.top > 1 {
                        scrollingDraft = true
                    }
                }
                view = current.superview
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            // A delayed drag belongs to long press, text selection or cursor placement.
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  area == startArea,
                  touchStart.duration(to: .now) < .milliseconds(400) else { return false }
            let window = pan.view?.window
            let delta = pan.translation(in: window)
            let direction = delta == .zero ? pan.velocity(in: window) : delta
            if !horizontalScroll && abs(direction.x) > abs(direction.y) * 1.5 {
                let right = direction.x > 0
                switch startArea {
                case .chat:
                    guard right == startOnLeft else { return false }
                    intent = right ? .history : .openBoard
                case .splitChat, .boardTitle:
                    guard right else { return false }
                    intent = .closeBoard
                }
            } else if startArea != .boardTitle && !scrollingDraft && direction.y > abs(direction.x) * 1.3 {
                intent = .keyboard
            }
            return intent != nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !(other is UIScreenEdgePanGestureRecognizer)
        }
    }
}
