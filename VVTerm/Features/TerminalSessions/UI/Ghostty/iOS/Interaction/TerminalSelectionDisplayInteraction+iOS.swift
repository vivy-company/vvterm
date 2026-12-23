#if os(iOS)
import UIKit

@available(iOS 17.0, *)
final class TerminalSelectionDisplayInteraction: UITextSelectionDisplayInteraction {
    override func layoutManagedSubviews() {
        super.layoutManagedSubviews()
        guard let input = textInput as? TerminalIMEProxyTextView,
              let snapshot = input.terminalOwner?.nativeSelectionSnapshot else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (visible, handle) in zip(
            [snapshot.selectionStartIsVisible, snapshot.selectionEndIsVisible], handleViews
        ) {
            if visible {
                handle.layer.mask = nil
            } else {
                // UIKit may show the handle again after layout. An empty transparent
                // mask keeps it from drawing until its buffer endpoint is visible.
                if handle.layer.mask == nil { handle.layer.mask = CALayer() }
                handle.isHidden = true
            }
        }
    }
}

extension GhosttyTerminalView {
    @available(iOS 17.0, *)
    var nativeSelectionDisplay: TerminalSelectionDisplayInteraction? {
        imeProxyTextView.interactions.lazy.compactMap { $0 as? TerminalSelectionDisplayInteraction }.first
    }

    func updateNativeSelectionDisplay() {
        guard #available(iOS 17.0, *), !isShuttingDown, !isPaused, window != nil,
              let display = nativeSelectionDisplay else { return }
        if display.isActivated == (nativeSelectedRange != nil) {
            // Keep the handles under the user's finger during a drag.
            if display.isActivated { display.layoutManagedSubviews() }
            return
        }

        // UIKit can ask us to clear selection from inside insertText. Finish the
        // text input transaction before changing the display's activation.
        DispatchQueue.main.async { [weak self, weak display] in
            guard let self, let display, !self.isShuttingDown, !self.isPaused, self.window != nil,
                  display.view === self.imeProxyTextView, display.textInput === self.imeProxyTextView,
                  self.imeProxyTextView.terminalOwner === self else { return }
            let visible = self.nativeSelectedRange != nil
            guard display.isActivated != visible else { return }
            display.isActivated = visible
            display.layoutManagedSubviews()
        }
    }
}
#endif
