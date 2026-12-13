//
//  ContentView.swift
//  VVTerm
//

import SwiftUI
#if os(macOS)
import AppKit
import StoreKit

struct ContentView: View {
    @ObservedObject var fileTabs: RemoteFileTabManager
    let fileBrowser: RemoteFileBrowserStore
    @ObservedObject var statsTabs: StatsTabManager
    let statsDependencies: ServerStatsScreenDependencies
    let terminalSecurityActions: TerminalSecurityActions
    let serverFormDependencies: ServerFormDependencies
    let workspaceSelectionStore: WorkspaceSelectionStore
    let voiceInputRuntimeStore: VoiceInputRuntimeStore
    let onOpenSettings: () -> Void
    private let makeLocalDiscoveryManager: LocalSSHDiscoveryManagerFactory
    @ObservedObject private var serverManager: ServerManager
    private let serverWakeCoordinator: ServerWakeCoordinator
    @ObservedObject private var engagementTracker: EngagementTracker
    private let tabManager: TerminalTabManager
    @StateObject private var terminalNavigation: TerminalSessionNavigationProjection
    @EnvironmentObject private var appLockManager: AppLockManager
    @EnvironmentObject private var storeManager: StoreManager
    @Environment(\.requestReview) private var requestReview
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var terminalThemeManager: TerminalThemeManager
    @EnvironmentObject private var viewTabConfigurationManager: ViewTabConfigurationManager

    // Re-injected into the AppKit-hosted sidebar/detail panes, since environment
    // values do not cross an NSHostingController boundary automatically.
    @EnvironmentObject private var ghosttyApp: GhosttyRuntime
    @EnvironmentObject private var terminalAccessoryPreferencesManager: TerminalAccessoryPreferencesManager
    @Environment(\.locale) private var locale
    @Environment(\.privacyModeEnabled) private var privacyModeEnabled
    // Republishes the hosted detail pane's command actions as scene focus
    // values so the menu commands (Cmd+T/W, tab nav, splits) can reach them.
    @StateObject private var commandBridge = MacShellCommandBridge()
    @StateObject private var windowChrome = MacWindowChromeState()

    @State private var selectedWorkspace: Workspace?
    @State private var selectedServer: Server?

    init(
        serverManager: ServerManager,
        serverWakeCoordinator: ServerWakeCoordinator,
        engagementTracker: EngagementTracker,
        tabManager: TerminalTabManager,
        fileTabs: RemoteFileTabManager,
        fileBrowser: RemoteFileBrowserStore,
        statsTabs: StatsTabManager,
        statsDependencies: ServerStatsScreenDependencies,
        terminalSecurityActions: TerminalSecurityActions,
        serverFormDependencies: ServerFormDependencies,
        workspaceSelectionStore: WorkspaceSelectionStore,
        voiceInputRuntimeStore: VoiceInputRuntimeStore,
        makeLocalDiscoveryManager: @escaping LocalSSHDiscoveryManagerFactory,
        onOpenSettings: @escaping () -> Void
    ) {
        _serverManager = ObservedObject(wrappedValue: serverManager)
        self.serverWakeCoordinator = serverWakeCoordinator
        _engagementTracker = ObservedObject(wrappedValue: engagementTracker)
        self.tabManager = tabManager
        _terminalNavigation = StateObject(
            wrappedValue: TerminalSessionNavigationProjection(
                sessionState: tabManager.sessionState
            )
        )
        _fileTabs = ObservedObject(wrappedValue: fileTabs)
        self.fileBrowser = fileBrowser
        _statsTabs = ObservedObject(wrappedValue: statsTabs)
        self.statsDependencies = statsDependencies
        self.terminalSecurityActions = terminalSecurityActions
        self.serverFormDependencies = serverFormDependencies
        self.workspaceSelectionStore = workspaceSelectionStore
        self.voiceInputRuntimeStore = voiceInputRuntimeStore
        self.makeLocalDiscoveryManager = makeLocalDiscoveryManager
        self.onOpenSettings = onOpenSettings
    }

    /// Whether the selected server has an open terminal, file, or stats tab.
    private var selectedServerHasOpenConnectionSurface: Bool {
        guard let selected = selectedServer else { return false }
        return hasOpenConnectionSurface(for: selected.id)
    }

    /// Whether any server has an open terminal, file, or stats tab.
    private var hasOpenConnectionSurfaces: Bool {
        !terminalNavigation.state.serverIdsWithTabs.isEmpty
            || fileTabs.tabsByServer.values.contains { !$0.isEmpty }
            || !statsTabs.serverIdsWithOpenTabs.isEmpty
            || !terminalNavigation.state.connectedServerIds.isEmpty
    }

    private var macSidebarContentIdentity: String {
        "\(locale.identifier)|\(privacyModeEnabled)"
    }

    private var macDetailContentIdentity: String {
        [
            selectedServer?.id.uuidString ?? "none",
            String(selectedServerHasOpenConnectionSurface),
            String(hasOpenConnectionSurfaces),
            String(describing: storeManager.accessState),
            colorScheme == .dark ? "dark" : "light",
            locale.identifier,
            String(privacyModeEnabled)
        ].joined(separator: "|")
    }

    private var isSidebarVisible: Bool {
        !windowChrome.isSidebarCollapsed
    }

    @ViewBuilder
    private var detailContent: some View {
        if let server = selectedServer {
            if selectedServerHasOpenConnectionSurface {
                TerminalServerToolbarProjectionHost(
                    serverId: server.id,
                    tabManager: tabManager
                ) { toolbarProjection in
                    ConnectionTerminalContainer(
                        tabManager: tabManager,
                        terminalToolbarProjection: toolbarProjection,
                        fileTabManager: fileTabs,
                        statsTabManager: statsTabs,
                        serverManager: serverManager,
                        fileBrowser: fileBrowser,
                        makeLocalDiscoveryManager: makeLocalDiscoveryManager,
                        statsDependencies: statsDependencies,
                        terminalSecurityActions: terminalSecurityActions,
                        serverFormDependencies: serverFormDependencies,
                        voiceInputRuntimeStore: voiceInputRuntimeStore,
                        server: server,
                        onOpenSettings: onOpenSettings,
                        onLeaveRoute: nil,
                        onDisconnectRoute: nil
                    )
                }
                .id(server.id)
            } else if !hasOpenConnectionSurfaces || storeManager.allowsProFeatures {
                MacEmptyDetailShell(title: server.name) {
                    ServerConnectEmptyState(server: server) {
                        connectToServer(server)
                    }
                }
            } else {
                MacEmptyDetailShell(title: server.name) {
                    MultiConnectionUpgradeEmptyState(server: server)
                }
            }
        } else {
            MacEmptyDetailShell(title: nil) {
                NoServerSelectedEmptyState()
            }
        }
    }

    private func hasOpenConnectionSurface(for serverId: UUID) -> Bool {
        terminalNavigation.state.tabCountsByServer[serverId, default: 0] > 0
            || !fileTabs.tabs(for: serverId).isEmpty
            || statsTabs.hasOpenTab(for: serverId)
            || terminalNavigation.state.connectedServerIds.contains(serverId)
    }

    private func connectToServer(_ server: Server) {
        Task {
            guard await appLockManager.ensureServerUnlocked(server) else { return }
            switch viewTabConfigurationManager.configuration.defaultTab {
            case .terminal:
                do {
                    let tab = try await tabManager.openTab(for: server)
                    await MainActor.run {
                        tabManager.sessionState.selectView(.terminal, for: server.id)
                        tabManager.sessionState.selectTab(tab.id, for: server.id)
                    }
                } catch {
                    // No-op: user cancelled biometric auth or the tab limit blocked the open.
                }
            case .files:
                await MainActor.run {
                    guard let fileTab = fileTabs.openTab(
                        for: server,
                        seedPath: nil,
                        hasProAccess: storeManager.allowsProFeatures
                    ) else { return }
                    fileBrowser.prepareNewTab(fileTab, duplicating: nil)
                    tabManager.sessionState.selectView(.files, for: server.id)
                    fileTabs.selectTab(fileTab)
                }
            case .stats:
                await MainActor.run {
                    _ = statsTabs.openTab(for: server.id)
                    tabManager.sessionState.selectView(.stats, for: server.id)
                }
            }
        }
    }

    private func toggleSidebar() {
        windowChrome.toggleSidebar()
    }

    /// Keeps workspace selection in sync with the shell.
    private func withSplitLifecycle<Content: View>(_ content: Content) -> some View {
        content
            .modifier(TerminalNotificationNavigationModifier { server in
                guard let server else { return }
                selectedWorkspace = serverManager.workspaces.first { $0.id == server.workspaceId }
                selectedServer = server
            })
            .onAppear {
                selectedWorkspace = WorkspaceSelectionPolicy.workspace(
                    current: selectedWorkspace,
                    available: serverManager.workspaces
                )
            }
            .onChange(of: serverManager.servers) { servers in
                if let selectedServer {
                    self.selectedServer = servers.first { $0.id == selectedServer.id }
                }
            }
            .onChange(of: serverManager.workspaces) { workspaces in
                selectedWorkspace = WorkspaceSelectionPolicy.workspace(
                    current: selectedWorkspace,
                    available: workspaces
                )
            }
    }

    /// AppKit hosts both panes inside an NSSplitViewController with no NSToolbar.
    private var macShellContent: some View {
        withSplitLifecycle(
            MacShellSplitHost(
                isSidebarCollapsed: windowChrome.isSidebarCollapsed,
                sidebarContentIdentity: macSidebarContentIdentity,
                detailContentIdentity: macDetailContentIdentity,
                windowChrome: windowChrome,
                onToggleSidebar: toggleSidebar,
                onSidebarCollapsedDidChange: { collapsed in
                    if windowChrome.isSidebarCollapsed != collapsed {
                        windowChrome.isSidebarCollapsed = collapsed
                    }
                },
                sidebar: {
                    withShellEnvironment(
                        ServerSidebarView(
                            serverManager: serverManager,
                            tabManager: tabManager,
                            fileTabs: fileTabs,
                            fileBrowser: fileBrowser,
                            statsTabs: statsTabs,
                            statsRuntimeStore: statsDependencies.runtimeStore,
                            terminalNavigation: terminalNavigation,
                            serverWakeCoordinator: serverWakeCoordinator,
                            serverFormDependencies: serverFormDependencies,
                            workspaceSelectionStore: workspaceSelectionStore,
                            makeLocalDiscoveryManager: makeLocalDiscoveryManager,
                            selectedWorkspace: $selectedWorkspace,
                            selectedServer: $selectedServer
                        )
                    )
                },
                detail: {
                    withShellEnvironment(
                        detailContent
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    )
                }
            )
            .ignoresSafeArea()
        )
    }

    /// Re-injects the environment the hosted panes require, since it does not
    /// cross the NSHostingController boundary.
    private func withShellEnvironment<V: View>(_ view: V) -> some View {
        view
            .environmentObject(ghosttyApp)
            .environmentObject(terminalThemeManager)
            .environmentObject(terminalAccessoryPreferencesManager)
            .environmentObject(appLockManager)
            .environmentObject(serverManager)
            .environmentObject(storeManager)
            .environmentObject(viewTabConfigurationManager)
            .environmentObject(commandBridge)
            .environmentObject(windowChrome)
            .environment(\.locale, locale)
            .environment(\.privacyModeEnabled, privacyModeEnabled)
            .installLiveServerIconArtwork()
    }

    private var platformContent: some View {
        macShellContent
            .onChange(of: engagementTracker.reviewRequestToken) { _ in
                requestReview()
            }
            .focusedSceneValue(\.toggleSidebar, toggleSidebar)
            .focusedSceneValue(\.isSidebarVisible, isSidebarVisible)
            .focusedSceneValue(\.serverViewTabActions, commandBridge.serverViewTabActions)
            .focusedSceneValue(\.terminalSplitActions, commandBridge.splitActions)
            .focusedSceneValue(\.activeServerId, commandBridge.activeServerId)
            .focusedSceneValue(\.activePaneId, commandBridge.activePaneId)
            .focusedSceneValue(\.openLocalSSHDiscovery, commandBridge.openLocalDiscovery)
            .background(
                MainWindowChromeBridge(windowChrome: windowChrome)
                    .frame(width: 0, height: 0)
            )
            .frame(minWidth: 800, minHeight: 500)
    }

    var body: some View {
        ServerWakeNoticeHost(coordinator: serverWakeCoordinator) {
            platformContent
        }
        .installLiveServerIconArtwork()
    }
}

private struct MacEmptyDetailShell<Content: View>: View {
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
