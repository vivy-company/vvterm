#if os(macOS)
import AppKit
import SwiftUI

/// Tracks a server heading or the complete sidebar list without taking clicks.
struct SidebarHoverArea: NSViewRepresentable {
    struct Location {
        let view: NSView
        let point: CGPoint
    }

    var tracksWindowMovement = false
    let onHover: (Location?) -> Void

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TrackingView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.tracksWindowMovement = tracksWindowMovement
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
        if tracksWindowMovement { view.refreshAfterLayout() }
    }

    static func dismantleNSView(_ view: TrackingView, coordinator: ()) {
        view.stopMonitoring()
        view.onHover = nil
    }

    final class TrackingView: NSView {
        override var isFlipped: Bool { true }
        var onHover: ((Location?) -> Void)?
        var tracksWindowMovement = false
        private var monitor: Any?
        private var refreshPending = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            // Observe movement before AppKit routes it to a child button or
            // glass view. Never consume events or follow another window.
            if tracksWindowMovement, window != nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseUp]) { [weak self] event in
                    guard let self, let window = self.window, event.window === window else { return event }
                    self.updateHover(with: event)
                    return event
                }
            }
            refreshAfterLayout()
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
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

        override func mouseExited(with event: NSEvent) {
            // A tracking area can be replaced while the pointer remains inside.
            onHover?(currentLocation)
        }

        // AppKit can move a row under a stationary pointer. Read its final
        // geometry after layout, outside SwiftUI's view update.
        func refreshAfterLayout() {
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
            guard NSApp.isActive, !isHiddenOrHasHiddenAncestor else {
                onHover?(nil)
                return
            }
            let point = convert(event.locationInWindow, from: nil)
            onHover?(visibleRect.contains(point) ? Location(view: self, point: point) : nil)
        }
    }
}
#endif
