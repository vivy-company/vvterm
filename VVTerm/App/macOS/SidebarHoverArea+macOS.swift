#if os(macOS)
import AppKit
import SwiftUI

/// One tracking area for the entire tab stack or server heading.
struct SidebarHoverArea: NSViewRepresentable {
    struct Location {
        let view: NSView
        let point: CGPoint
    }

    let onHover: (Location?) -> Void

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TrackingView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onHover = onHover
        view.addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.activeInActiveApp, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
            owner: view,
            userInfo: nil
        ))
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onHover = onHover
    }

    static func dismantleNSView(_ view: TrackingView, coordinator: ()) {
        view.onHover = nil
    }

    final class TrackingView: NSView {
        override var isFlipped: Bool { true }
        var onHover: ((Location?) -> Void)?
        private var refreshPending = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            refreshAfterLayout()
        }

        override func viewDidHide() {
            super.viewDidHide()
            refreshAfterLayout()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            refreshAfterLayout()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            refreshAfterLayout()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func mouseEntered(with event: NSEvent) { updateHover(with: event) }
        override func mouseMoved(with event: NSEvent) { updateHover(with: event) }
        override func mouseExited(with event: NSEvent) { onHover?(nil) }

        // AppKit can move a row under a stationary pointer. Read its final
        // geometry after layout, outside SwiftUI's view update.
        private func refreshAfterLayout() {
            guard !refreshPending else { return }
            refreshPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshPending = false
                self.onHover?(self.currentLocation)
            }
        }

        private var currentLocation: Location? {
            guard let window, NSApp.isActive, window.isVisible, !isHiddenOrHasHiddenAncestor else { return nil }
            let location = NSEvent.mouseLocation
            let point = convert(window.convertPoint(fromScreen: location), from: nil)
            guard visibleRect.contains(point) else { return nil }
            let front = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0)
            // A click-through tooltip can overlap its own anchor at a screen edge.
            guard front == window.windowNumber || window.childWindows?.contains(where: {
                $0.windowNumber == front && $0.ignoresMouseEvents
            }) == true else { return nil }
            return Location(view: self, point: point)
        }

        private func updateHover(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            onHover?(visibleRect.contains(point) ? Location(view: self, point: point) : nil)
        }
    }
}
#endif
