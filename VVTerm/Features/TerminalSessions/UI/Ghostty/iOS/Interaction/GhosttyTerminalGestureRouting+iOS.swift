//
//  GhosttyTerminalGestureRouting+iOS.swift
//  VVTerm
//
//  iOS terminal gesture-recognizer routing.
//

#if os(iOS)
import UIKit
import os

// MARK: - Gesture Recognizer Delegate

extension GhosttyTerminalView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer == nativeSelectionHandlePanRecognizer {
            guard #available(iOS 17.0, *) else { return false }
            let point = touch.location(in: self)
            guard canInteractWithTerminalContent,
                  let handle = nativeSelectionHandle(at: point),
                  let range = nativeSelectedRange else {
                nativeSelectionHandleDrag = nil
                return false
            }
            let offset = handle == .start ? range.location : nativeSelectionSnapshot.upperBound(of: range)
            let caret = nativeSelectionSnapshot.caretRect(for: offset)
            // UIKit may reset pan translation when recognition starts. Retain the
            // accepted touch position instead of reconstructing it at that point.
            nativeSelectionHandleDrag = (handle, CGPoint(x: caret.minX - point.x, y: caret.midY - point.y))
            return true
        }
        if gestureRecognizer == nativeSelectionLongPressRecognizer {
            guard canInteractWithTerminalContent else { return false }
            return !isPointOnNativeSelectionHandleHitArea(touch.location(in: self))
        }
        if gestureRecognizer == directTouchTapRecognizer {
            guard canInteractWithTerminalContent else { return false }
            let location = touch.location(in: self)
            return !isPointOnNativeSelectionHandleHitArea(location)
        }
        if gestureRecognizer == pinchRecognizer {
            return canHandlePinchZoom
        }
        return true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer == scrollRecognizer {
            return canInteractWithTerminalContent
                && !hasActiveSelectionInteraction
                && !isPinchingTerminalZoom
                && shouldAllowScrollGesture(gestureRecognizer, touchType: .indirectPointer)
        }

        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer == nativeSelectionHandlePanRecognizer || otherGestureRecognizer == nativeSelectionHandlePanRecognizer {
            return false
        }
        if gestureRecognizer == directTouchTapRecognizer || otherGestureRecognizer == directTouchTapRecognizer {
            return false
        }
        if nativeSelectionInteractionActive || nativeSelectedRange != nil,
           gestureRecognizer == scrollRecognizer || otherGestureRecognizer == scrollRecognizer {
            return false
        }
        if gestureRecognizer == pinchRecognizer || otherGestureRecognizer == pinchRecognizer {
            return false
        }
        // Allow the remaining compatible gestures to recognize simultaneously.
        return true
    }
}

extension GhosttyTerminalView {
    var allowsHostTextSelection: Bool {
        TerminalSelectionRoutingPolicy.shouldAllowHostSelection(
            terminalMouseCaptured: surface?.mouseCaptured == true,
            selectionInteractionActive: hasActiveSelectionInteraction
        )
    }

    var hasActiveSelectionInteraction: Bool {
        nativeSelectionInteractionActive
            || nativeSelectedRange != nil
            || prefersNativeSelectionFirstResponder
    }

    func shouldAllowScrollGesture(
        _ gestureRecognizer: UIGestureRecognizer,
        touchType: UITouch.TouchType
    ) -> Bool {
        TerminalPointerInputRoutingPolicy.shouldAllowScrollGesture(
            isIndirectPointer: touchType == .indirectPointer,
            isPointerButtonPressed: !gestureRecognizer.buttonMask.isEmpty,
            hasActiveTerminalPointerButton: activePointerButton != nil
        )
    }
}
#endif
