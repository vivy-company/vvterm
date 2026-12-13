//
//  MacShellSplitHost.swift
//  VVTerm
//
//  AppKit-owned macOS split shell: hosts the SwiftUI sidebar and detail panes
//  inside an NSSplitViewController wrapped in a container NSViewController so a
//  single stationary sidebar toggle button stays pinned above the split view.
//

#if os(macOS)
import AppKit
import Combine
import SwiftUI

nonisolated enum MacShellContentReplacementPolicy {
    static func shouldReplace(current: AnyHashable?, next: AnyHashable) -> Bool {
        current != next
    }
}

/// Wraps an `NSSplitViewController` (sidebar + detail) and bridges it into the
/// SwiftUI `WindowGroup`. The hosted SwiftUI panes are passed in already
/// wrapped with the required environment, since environment values do not flow
/// across an `NSHostingController` boundary automatically.
struct MacShellSplitHost<Sidebar: View, Detail: View>: NSViewControllerRepresentable {
    let isSidebarCollapsed: Bool
    let sidebarContentIdentity: AnyHashable
    let detailContentIdentity: AnyHashable
    var windowChrome: MacWindowChromeState? = nil
    var onToggleSidebar: () -> Void = {}
    var onSidebarCollapsedDidChange: (Bool) -> Void = { _ in }
    var sidebarMinWidth: CGFloat = 200
    var sidebarIdealWidth: CGFloat = 250
    var sidebarMaxWidth: CGFloat = 300
    @ViewBuilder var sidebar: () -> Sidebar
    @ViewBuilder var detail: () -> Detail

    func makeCoordinator() -> MacShellSplitHostCoordinator {
        MacShellSplitHostCoordinator()
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsViewController: NSViewController,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, width.isFinite,
              let height = proposal.height, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    func makeNSViewController(context: Context) -> NSViewController {
        let coordinator = context.coordinator

        let sidebarHC = NSHostingController(rootView: AnyView(sidebar()))
        let detailHC = NSHostingController(rootView: AnyView(detail()))
        // The split view sizes its panes. Their contents must not enlarge the window.
        sidebarHC.sizingOptions = []
        detailHC.sizingOptions = []
        // Compact custom headers sit directly at the top of each pane; opt out of
        // system titlebar safe-area insets and scroll-edge pockets.
        sidebarHC.safeAreaRegions = []
        detailHC.safeAreaRegions = []
        coordinator.sidebarHostingController = sidebarHC
        coordinator.detailHostingController = detailHC
        coordinator.sidebarContentIdentity = sidebarContentIdentity
        coordinator.detailContentIdentity = detailContentIdentity

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarHC)
        sidebarItem.minimumThickness = sidebarMinWidth
        sidebarItem.maximumThickness = sidebarMaxWidth
        sidebarItem.canCollapse = true
        sidebarItem.holdingPriority = NSLayoutConstraint.Priority(260)
        sidebarItem.titlebarSeparatorStyle = .none
        coordinator.sidebarItem = sidebarItem

        let detailItem = NSSplitViewItem(viewController: detailHC)
        detailItem.minimumThickness = 400
        detailItem.canCollapse = false
        detailItem.titlebarSeparatorStyle = .none

        let splitVC = ShellSplitViewController()
        splitVC.splitView.dividerStyle = .thin
        splitVC.splitView.autosaveName = "vvterm.mac.sidebar"
        splitVC.initialSidebarWidth = sidebarIdealWidth
        splitVC.onToggleSidebar = onToggleSidebar
        splitVC.onSidebarCollapsedDidChange = onSidebarCollapsedDidChange
        splitVC.addSplitViewItem(sidebarItem)
        splitVC.addSplitViewItem(detailItem)
        coordinator.splitViewController = splitVC

        // Apply initial collapse state.
        sidebarItem.isCollapsed = isSidebarCollapsed

        let containerVC = MacShellContainerViewController(splitViewController: splitVC)
        if let windowChrome {
            containerVC.configurePinnedSidebarToggle(windowChrome: windowChrome)
        }
        return containerVC
    }

    func updateNSViewController(_ nsViewController: NSViewController, context: Context) {
        let coordinator = context.coordinator
        if MacShellContentReplacementPolicy.shouldReplace(
            current: coordinator.sidebarContentIdentity,
            next: sidebarContentIdentity
        ) {
            coordinator.sidebarContentIdentity = sidebarContentIdentity
            coordinator.sidebarHostingController?.rootView = AnyView(sidebar())
        }
        if MacShellContentReplacementPolicy.shouldReplace(
            current: coordinator.detailContentIdentity,
            next: detailContentIdentity
        ) {
            coordinator.detailContentIdentity = detailContentIdentity
            coordinator.detailHostingController?.rootView = AnyView(detail())
        }
        if let containerVC = nsViewController as? MacShellContainerViewController {
            let splitVC = containerVC.splitViewController
            splitVC.onToggleSidebar = onToggleSidebar
            splitVC.onSidebarCollapsedDidChange = onSidebarCollapsedDidChange
            if let windowChrome {
                containerVC.configurePinnedSidebarToggle(windowChrome: windowChrome)
            }
            splitVC.applySidebarCollapsed(isSidebarCollapsed)
        } else if let item = coordinator.sidebarItem, item.isCollapsed != isSidebarCollapsed {
            item.animator().isCollapsed = isSidebarCollapsed
        }
    }
}

final class MacShellSplitHostCoordinator {
    var splitViewController: ShellSplitViewController?
    var sidebarHostingController: NSHostingController<AnyView>?
    var detailHostingController: NSHostingController<AnyView>?
    var sidebarItem: NSSplitViewItem?
    var sidebarContentIdentity: AnyHashable?
    var detailContentIdentity: AnyHashable?
}

/// Stationary sidebar toggle button pinned above the split view so it stays
/// anchored next to the traffic lights while the sidebar slides in/out behind it.
private struct MacPinnedSidebarToggleView: View {
    @ObservedObject var windowChrome: MacWindowChromeState
    let onToggle: () -> Void

    var body: some View {
        MacCompactHeaderButton(
            systemImage: "sidebar.left",
            help: windowChrome.isSidebarCollapsed
                ? String(localized: "Show Sidebar")
                : String(localized: "Hide Sidebar"),
            accessibilityIdentifier: "vvterm.sidebar.toggle",
            action: onToggle
        )
    }
}

/// Hosts `ShellSplitViewController` alongside a stationary top-leading sidebar
/// toggle button without adding extra arranged subviews to `NSSplitView`.
final class MacShellContainerViewController: NSViewController {
    let splitViewController: ShellSplitViewController

    private weak var configuredWindowChrome: MacWindowChromeState?
    private var pinnedToggleHost: NSHostingView<MacPinnedSidebarToggleView>?
    private var pinnedLeadingConstraint: NSLayoutConstraint?
    private var pinnedTopConstraint: NSLayoutConstraint?
    private var chromeMetricsCancellable: AnyCancellable?

    init(splitViewController: ShellSplitViewController) {
        self.splitViewController = splitViewController
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let container = NSView(frame: .zero)
        addChild(splitViewController)
        let splitRoot = splitViewController.view
        splitRoot.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(splitRoot)
        NSLayoutConstraint.activate([
            splitRoot.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            splitRoot.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            splitRoot.topAnchor.constraint(equalTo: container.topAnchor),
            splitRoot.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        view = container
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if let window = view.window {
            MainWindowChromeBridge.configure(window)
            configuredWindowChrome?.update(from: window)
        }
    }

    func configurePinnedSidebarToggle(windowChrome: MacWindowChromeState) {
        _ = view
        if configuredWindowChrome === windowChrome, pinnedToggleHost != nil {
            updatePinnedToggleConstraints(metrics: windowChrome.metrics)
            return
        }
        configuredWindowChrome = windowChrome
        pinnedToggleHost?.removeFromSuperview()

        let toggleView = MacPinnedSidebarToggleView(windowChrome: windowChrome) { [weak self] in
            self?.splitViewController.toggleSidebar(nil)
        }
        let host = NSHostingView(rootView: toggleView)
        // Opt out of titlebar safe-area insets so the pinned toggle stays aligned
        // on the exact same vertical centerline as the window traffic lights.
        host.safeAreaRegions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host, positioned: .above, relativeTo: splitViewController.view)

        let size = MacWindowChromeMetrics.sidebarToggleSize
        let leading = host.leadingAnchor.constraint(
            equalTo: view.leadingAnchor,
            constant: windowChrome.metrics.leadingTrafficLightInset
        )
        let top = host.topAnchor.constraint(
            equalTo: view.topAnchor,
            constant: (windowChrome.metrics.headerHeight - size) / 2
        )
        NSLayoutConstraint.activate([
            leading,
            top,
            host.widthAnchor.constraint(equalToConstant: size),
            host.heightAnchor.constraint(equalToConstant: size)
        ])

        pinnedToggleHost = host
        pinnedLeadingConstraint = leading
        pinnedTopConstraint = top
        chromeMetricsCancellable = windowChrome.$metrics
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] metrics in
                self?.updatePinnedToggleConstraints(metrics: metrics)
            }
    }

    private func updatePinnedToggleConstraints(metrics: MacWindowChromeMetrics) {
        let size = MacWindowChromeMetrics.sidebarToggleSize
        pinnedLeadingConstraint?.constant = metrics.leadingTrafficLightInset
        pinnedTopConstraint?.constant = (metrics.headerHeight - size) / 2
    }
}

/// NSSplitViewController that applies an initial sidebar width once, since
/// NSSplitViewItem has no "ideal" thickness.
final class ShellSplitViewController: NSSplitViewController {
    var initialSidebarWidth: CGFloat = 250
    var onToggleSidebar: (() -> Void)?
    var onSidebarCollapsedDidChange: ((Bool) -> Void)?
    private var didApplyInitialWidth = false
    private var isUpdatingCollapseProgrammatically = false
    private var programmaticCollapseGeneration: UInt64 = 0

    func applySidebarCollapsed(_ collapsed: Bool, completion: (@MainActor () -> Void)? = nil) {
        guard let item = splitViewItems.first, item.isCollapsed != collapsed else {
            completion?()
            return
        }
        programmaticCollapseGeneration &+= 1
        let generation = programmaticCollapseGeneration
        isUpdatingCollapseProgrammatically = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true
            item.animator().isCollapsed = collapsed
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.programmaticCollapseGeneration == generation {
                    self.isUpdatingCollapseProgrammatically = false
                }
                completion?()
            }
        })
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        guard !isUpdatingCollapseProgrammatically,
              let sidebarItem = splitViewItems.first else { return }
        let collapsed = sidebarItem.isCollapsed
        DispatchQueue.main.async { [weak self] in
            self?.onSidebarCollapsedDidChange?(collapsed)
        }
    }

    /// Route sidebar toggle through SwiftUI's visibility state (single source of
    /// truth) instead of letting NSSplitViewController collapse the item directly.
    override func toggleSidebar(_ sender: Any?) {
        if let onToggleSidebar {
            onToggleSidebar()
        } else {
            super.toggleSidebar(sender)
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if let window = view.window {
            MainWindowChromeBridge.configure(window)
        }
        if !didApplyInitialWidth {
            didApplyInitialWidth = true
            // Only set the initial position when autosave did not already restore one.
            if splitView.arrangedSubviews.count >= 2 {
                let current = splitView.arrangedSubviews[0].frame.width
                if current < 1 || current.isNaN {
                    splitView.setPosition(initialSidebarWidth, ofDividerAt: 0)
                }
            }
        }
    }
}
#endif
