import SwiftUI
#if os(macOS)
import AppKit
import StoreKit

struct MacEmptyDetailShell<Content: View>: View {
    let title: String?
    @ViewBuilder let content: () -> Content

    @EnvironmentObject private var windowChrome: MacWindowChromeState

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                MacWindowDragArea()

                if let title, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }
            }
            .macDetailHeaderLeadingPadding(windowChrome: windowChrome, base: 12)
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity)
            .frame(height: windowChrome.metrics.headerHeight)

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
    }
}

struct MainWindowChromeBridge: NSViewRepresentable {
    let windowChrome: MacWindowChromeState

    func makeNSView(context: Context) -> NSView {
        WindowObserverView(windowChrome: windowChrome)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? WindowObserverView else { return }
        view.windowChrome = windowChrome
        view.applyIfPossible()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? WindowObserverView)?.removeObservers()
    }

    static func bringMainWindowForward(in windows: [NSWindow]) -> Bool {
        guard let window = windows.first(where: { containsMarker($0.contentView) }) else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return true
    }

    private static func containsMarker(_ view: NSView?) -> Bool {
        guard let view else { return false }
        return view is WindowObserverView || view.subviews.contains { containsMarker($0) }
    }

    private static let compactTitlebarToolbarIdentifier = NSToolbar.Identifier("vvterm.compact.titlebar")

    static func configure(_ window: NSWindow) {
        // An empty unifiedCompact toolbar gives AppKit's native compact titlebar
        // height (~40pt) and permanently centered traffic lights that never snap
        // back across sidebar toggles or window resizes, with zero toolbar items.
        if window.toolbar?.identifier != compactTitlebarToolbarIdentifier {
            let toolbar = NSToolbar(identifier: compactTitlebarToolbarIdentifier)
            toolbar.displayMode = .iconOnly
            toolbar.allowsUserCustomization = false
            window.toolbar = toolbar
        }
        if window.toolbarStyle != .unifiedCompact {
            window.toolbarStyle = .unifiedCompact
        }
        if !window.title.isEmpty {
            window.title = ""
        }
        if !window.subtitle.isEmpty {
            window.subtitle = ""
        }
        if window.backgroundColor != .windowBackgroundColor {
            window.backgroundColor = .windowBackgroundColor
        }
        if window.titleVisibility != .hidden {
            window.titleVisibility = .hidden
        }
        if !window.titlebarAppearsTransparent {
            window.titlebarAppearsTransparent = true
        }
        if window.titlebarSeparatorStyle != .none {
            window.titlebarSeparatorStyle = .none
        }
        // Keep the content area interactive. Enabling background dragging here
        // causes terminal clicks and drag-to-select gestures to start moving the window.
        if window.isMovableByWindowBackground {
            window.isMovableByWindowBackground = false
        }
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
    }

    final class WindowObserverView: NSView {
        var windowChrome: MacWindowChromeState
        private var observers: [NSObjectProtocol] = []

        init(windowChrome: MacWindowChromeState) {
            self.windowChrome = windowChrome
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var intrinsicContentSize: NSSize { .zero }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            installObservers()
            applyIfPossible()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            applyIfPossible()
        }

        func applyIfPossible() {
            guard let window else { return }
            MainWindowChromeBridge.configure(window)
            Task { @MainActor [weak self, weak window] in
                guard let self, let window else { return }
                self.windowChrome.update(from: window)
            }
        }

        func removeObservers() {
            let center = NotificationCenter.default
            observers.forEach(center.removeObserver)
            observers.removeAll()
        }

        private func installObservers() {
            removeObservers()
            guard let window else { return }

            let center = NotificationCenter.default
            observers = [
                NSWindow.didResizeNotification,
                NSWindow.didEndLiveResizeNotification,
                NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
                NSWindow.didBecomeKeyNotification
            ].map { name in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.applyIfPossible()
                    }
                }
            }
        }

        isolated deinit {
            removeObservers()
        }
    }
}
#endif

#Preview("App Shell") {
    AppPreviewComposition().rootView
}
