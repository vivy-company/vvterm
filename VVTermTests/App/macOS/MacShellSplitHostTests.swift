#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import VVTerm

struct MacShellSplitHostTests {
    @MainActor @Test
    func shellExtendsFullHeightWithNoToolbarAndCollapsesSidebar() async throws {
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
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true

        for height in [frame.height, 850, 500] {
            window.setFrame(NSRect(origin: .zero, size: CGSize(width: frame.width, height: height)), display: false)
            host.view.layoutSubtreeIfNeeded()
            let split = try #require(splitView(in: host.view))
            #expect(window.toolbar?.items.isEmpty ?? true)
            #expect(abs(window.frame.height - height) <= 1)
            #expect(split.arrangedSubviews.count == 2)
            for pane in split.arrangedSubviews {
                let bounds = pane.convert(pane.bounds, to: nil)
                #expect(abs(bounds.minY - window.contentLayoutRect.minY) <= 1)
                #expect(abs(bounds.maxY - window.frame.height) <= 1)
            }
        }
    }

    @MainActor @Test
    func programmaticSidebarCollapseTogglesCleanlyWithoutToolbar() async throws {
        let splitVC = ShellSplitViewController()
        let sidebarHC = NSHostingController(rootView: AnyView(Text("Sidebar")))
        let detailHC = NSHostingController(rootView: AnyView(Text("Detail")))
        sidebarHC.safeAreaRegions = []
        detailHC.safeAreaRegions = []
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarHC)
        sidebarItem.canCollapse = true
        sidebarItem.titlebarSeparatorStyle = .none
        let detailItem = NSSplitViewItem(viewController: detailHC)
        detailItem.titlebarSeparatorStyle = .none
        splitVC.addSplitViewItem(sidebarItem)
        splitVC.addSplitViewItem(detailItem)

        let window = NSWindow(contentViewController: splitVC)
        window.setContentSize(NSSize(width: 900, height: 600))
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        #expect(window.toolbar?.items.isEmpty ?? true)
        #expect(sidebarItem.titlebarSeparatorStyle == .none)
        #expect(detailItem.titlebarSeparatorStyle == .none)
        #expect(sidebarHC.safeAreaRegions.isEmpty)
        #expect(detailHC.safeAreaRegions.isEmpty)

        for collapsed in [true, false, true, false] {
            await withCheckedContinuation { continuation in
                splitVC.applySidebarCollapsed(collapsed) {
                    continuation.resume()
                }
            }
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(sidebarItem.isCollapsed == collapsed)
            #expect(window.toolbar?.items.isEmpty ?? true)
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

    @MainActor @Test
    func trafficLightsCenterInsideCompactHeaderAndPinnedToggleStaysStationary() async throws {
        let chrome = MacWindowChromeState()
        let splitVC = ShellSplitViewController()
        let sidebarHC = NSHostingController(rootView: AnyView(Text("Sidebar")))
        let detailHC = NSHostingController(rootView: AnyView(Text("Detail")))
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarHC)
        sidebarItem.canCollapse = true
        splitVC.addSplitViewItem(sidebarItem)
        splitVC.addSplitViewItem(NSSplitViewItem(viewController: detailHC))

        let containerVC = MacShellContainerViewController(splitViewController: splitVC)
        containerVC.configurePinnedSidebarToggle(windowChrome: chrome)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        MainWindowChromeBridge.configure(window)
        window.contentViewController = containerVC
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        window.layoutIfNeeded()

        chrome.update(from: window)
        let closeButton = try #require(window.standardWindowButton(.closeButton))
        let closeInWindow = closeButton.convert(closeButton.bounds, to: nil)
        let centerFromTop = window.frame.height - closeInWindow.midY
        #expect(abs(centerFromTop - chrome.metrics.headerHeight / 2) <= 1)
        #expect(window.toolbar?.items.isEmpty == true)
        #expect(window.toolbarStyle == .unifiedCompact)
        #expect(splitVC.splitView.arrangedSubviews.count == 2)

        // Collapsing and expanding the sidebar must not shift the traffic lights.
        for collapsed in [true, false] {
            await withCheckedContinuation { continuation in
                splitVC.applySidebarCollapsed(collapsed) {
                    continuation.resume()
                }
            }
            window.layoutIfNeeded()
            let updatedClose = closeButton.convert(closeButton.bounds, to: nil)
            let updatedCenterFromTop = window.frame.height - updatedClose.midY
            #expect(abs(updatedCenterFromTop - centerFromTop) <= 0.5)
            #expect(abs(updatedClose.minX - closeInWindow.minX) <= 0.5)
        }
    }

    @Test
    func windowChromeMetricsAdaptToTrafficLightsAndFullScreen() {
        let windowed = MacWindowChromeMetrics.resolve(
            titlebarHeight: 40,
            zoomButtonMaxX: 72,
            isFullScreen: false
        )
        #expect(windowed.headerHeight == 40)
        #expect(windowed.leadingTrafficLightInset == 82)
        #expect(windowed.collapsedDetailLeadingInset == 116.0)
        #expect(!windowed.isFullScreen)

        let sequoiaWindowed = MacWindowChromeMetrics.resolve(
            titlebarHeight: 38,
            zoomButtonMaxX: 70,
            isFullScreen: false
        )
        #expect(sequoiaWindowed.headerHeight == 38)
        #expect(sequoiaWindowed.leadingTrafficLightInset == 80)

        let fullScreen = MacWindowChromeMetrics.resolve(
            titlebarHeight: 40,
            zoomButtonMaxX: 72,
            isFullScreen: true
        )
        #expect(fullScreen.headerHeight == MacWindowChromeMetrics.defaultHeaderHeight)
        #expect(fullScreen.leadingTrafficLightInset == MacWindowChromeMetrics.fullScreenLeadingInset)
        #expect(fullScreen.isFullScreen)

        let taller = MacWindowChromeMetrics.resolve(
            titlebarHeight: 44,
            zoomButtonMaxX: nil,
            isFullScreen: false
        )
        #expect(taller.headerHeight == 44)
        #expect(taller.leadingTrafficLightInset == MacWindowChromeMetrics.defaultTrafficLightInset)
    }

    @Test
    func floatingTooltipOriginPlacesToTrailingAndClampsToScreen() {
        let screen = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let anchor = NSRect(x: 20, y: 500, width: 220, height: 32)
        let panelSize = NSSize(width: 260, height: 90)

        let trailingOrigin = MacFloatingTooltipPresenter.resolveOrigin(
            anchorRect: anchor,
            panelSize: panelSize,
            visibleScreenFrame: screen
        )
        #expect(trailingOrigin.x == 248)
        #expect(trailingOrigin.y == 446)

        // Near right edge flips to leading side.
        let rightAnchor = NSRect(x: 960, y: 500, width: 220, height: 32)
        let flippedOrigin = MacFloatingTooltipPresenter.resolveOrigin(
            anchorRect: rightAnchor,
            panelSize: panelSize,
            visibleScreenFrame: screen
        )
        #expect(flippedOrigin.x == 692)
    }

    @Test
    func tilingPaneChromePositionPropagatesTopLeftAndTopEdgeAcrossSplitTree() {
        let root = MacTerminalPaneChromePosition.root(hasSplits: true)
        let (left, right) = root.children(for: .horizontal)
        #expect(left == MacTerminalPaneChromePosition(isTopLeft: true, isTopEdge: true, hasSplits: true))
        #expect(right == MacTerminalPaneChromePosition(isTopLeft: false, isTopEdge: true, hasSplits: true))

        let (topRight, bottomRight) = right.children(for: .vertical)
        #expect(topRight == MacTerminalPaneChromePosition(isTopLeft: false, isTopEdge: true, hasSplits: true))
        #expect(bottomRight == MacTerminalPaneChromePosition(isTopLeft: false, isTopEdge: false, hasSplits: true))
    }

    @Test
    func flatTileLayoutResolvesSplitRectsAndExpandsZoomedPane() throws {
        let p1 = UUID()
        let p2 = UUID()
        let p3 = UUID()
        let layout = TerminalSplitNode.split(
            TerminalSplitNode.Split(
                direction: .horizontal,
                ratio: 0.5,
                left: .leaf(paneId: p1),
                right: .split(
                    TerminalSplitNode.Split(
                        direction: .vertical,
                        ratio: 0.5,
                        left: .leaf(paneId: p2),
                        right: .leaf(paneId: p3)
                    )
                )
            )
        )

        let normal = TerminalSplitTileLayout.resolve(
            layout: layout,
            rootPaneId: p1,
            focusedPaneId: p3,
            isSplitZoomed: false,
            in: CGSize(width: 1000, height: 600)
        )
        #expect(normal.hasSplits)
        #expect(normal.panes.map(\.id) == [p1, p2, p3])
        #expect(normal.dividers.count == 2)
        let leftPane = try #require(normal.panes.first { $0.id == p1 })
        let bottomRightPane = try #require(normal.panes.first { $0.id == p3 })
        #expect(leftPane.position == MacTerminalPaneChromePosition(isTopLeft: true, isTopEdge: true, hasSplits: true))
        #expect(bottomRightPane.position == MacTerminalPaneChromePosition(isTopLeft: false, isTopEdge: false, hasSplits: true))
        #expect(abs(leftPane.rect.width - 499.5) < 0.5)
        #expect(abs(bottomRightPane.rect.origin.x - 500.5) < 0.5)
        #expect(abs(bottomRightPane.rect.origin.y - 300.5) < 0.5)

        let zoomed = TerminalSplitTileLayout.resolve(
            layout: layout,
            rootPaneId: p1,
            focusedPaneId: p3,
            isSplitZoomed: true,
            in: CGSize(width: 1000, height: 600)
        )
        let zoomedFocus = try #require(zoomed.panes.first { $0.id == p3 })
        #expect(zoomedFocus.rect == CGRect(x: 0, y: 0, width: 1000, height: 600))
        #expect(zoomedFocus.position == .root(hasSplits: false))
    }

    @Test
    func detailLeadingPaddingGlidesWithoutJumpingDuringSidebarCollapseAndExpand() {
        let metrics = MacWindowChromeMetrics(
            headerHeight: 40,
            leadingTrafficLightInset: 82,
            isFullScreen: false
        )
        let base: CGFloat = 12
        let clearX = metrics.collapsedDetailLeadingInset // 116

        // Sweep detailOriginX from open (250) down to collapsed (0):
        // The title's window-space X (detailOriginX + padding) must decrease monotonically
        // down to clearX and then stay parked at clearX with zero jump or overlap.
        let origins: [CGFloat] = [250, 200, 150, 110, 104, 80, 40, 10, 0]
        var previousWindowX = CGFloat.greatestFiniteMagnitude
        for originX in origins {
            let padding = metrics.detailLeadingPadding(base: base, detailOriginX: originX)
            let windowX = originX + padding
            #expect(windowX >= clearX, "Title must never overlap traffic lights or pinned sidebar toggle")
            #expect(windowX <= previousWindowX, "Title must glide monotonically without jumping backward")
            if originX >= clearX - base {
                #expect(padding == base)
            } else {
                #expect(windowX == clearX)
            }
            previousWindowX = windowX
        }
    }
}
#endif
