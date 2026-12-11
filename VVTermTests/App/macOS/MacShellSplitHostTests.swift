#if os(macOS)
import SwiftUI
import Testing
@testable import VVTerm

struct MacShellSplitHostTests {
    @MainActor @Test
    func restoredWindowExtendsPanesBehindToolbarAndKeepsContentInside() throws {
        let shell = MacShellSplitHost(
            isSidebarCollapsed: false,
            sidebarContentIdentity: "sidebar",
            detailContentIdentity: "detail",
            sidebar: {
                VStack {
                    ScrollView { Text("Servers") }
                    Text("Workspace")
                }
            },
            detail: { Color.clear.frame(minHeight: 900) }
        )
        let frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingController(rootView: shell.ignoresSafeArea())
        window.contentViewController = host
        window.toolbarStyle = .unified
        window.toolbar = NSToolbar(identifier: "MacShellSplitHostTests")

        for height in [frame.height, 850, 500] {
            window.setFrame(NSRect(origin: .zero, size: CGSize(width: frame.width, height: height)), display: false)
            host.view.layoutSubtreeIfNeeded()
            let split = try #require(splitView(in: host.view))
            #expect(abs(window.frame.height - height) <= 1)
            #expect(split.arrangedSubviews.count == 2)
            for pane in split.arrangedSubviews {
                let bounds = pane.convert(pane.bounds, to: nil)
                #expect(abs(bounds.minY - window.contentLayoutRect.minY) <= 1)
                #expect(abs(bounds.maxY - window.frame.height) <= 1)
                let usable = pane.convert(pane.safeAreaRect, to: nil)
                #expect(abs(usable.maxY - window.contentLayoutRect.maxY) <= 1)
            }
        }
    }

    @MainActor
    private func splitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView { return split }
        return view.subviews.lazy.compactMap { splitView(in: $0) }.first
    }

    @Test
    func hostedRootsAreKeptForUnchangedContentIdentity() {
        let identity = AnyHashable("server-a|connected|dark")

        #expect(
            MacShellContentReplacementPolicy.shouldReplace(
                current: identity,
                next: identity
            ) == false
        )
        #expect(
            MacShellContentReplacementPolicy.shouldReplace(
                current: identity,
                next: AnyHashable("server-b|connected|dark")
            )
        )
    }
}
#endif
