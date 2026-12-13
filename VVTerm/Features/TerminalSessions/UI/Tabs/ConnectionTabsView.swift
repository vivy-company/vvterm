//
//  ConnectionTabsView.swift
//  VVTerm
//

import SwiftUI

struct TerminalServerToolbarProjectionHost<Content: View>: View {
    @StateObject private var projection: TerminalServerToolbarProjection
    private let content: (TerminalServerToolbarProjection) -> Content

    init(
        serverId: UUID,
        tabManager: TerminalTabManager,
        @ViewBuilder content: @escaping (TerminalServerToolbarProjection) -> Content
    ) {
        _projection = StateObject(
            wrappedValue: TerminalServerToolbarProjection(
                serverId: serverId,
                tabManager: tabManager
            )
        )
        self.content = content
    }

    var body: some View {
        content(projection)
    }
}

// MARK: - Connection Terminal Container

struct ConnectionTerminalContainer: View {
    let tabManager: TerminalTabManager
    let terminalToolbarProjection: TerminalServerToolbarProjection
    @ObservedObject var terminalContent: TerminalServerContentProjection
    @ObservedObject var remoteSessionCoordinator: TerminalRemoteSessionCoordinator
    @ObservedObject var fileTabManager: RemoteFileTabManager
    #if os(macOS)
    @ObservedObject var statsTabManager: StatsTabManager
    #endif
    let serverManager: ServerManager
    let fileBrowser: RemoteFileBrowserStore
    let makeLocalDiscoveryManager: LocalSSHDiscoveryManagerFactory
    let statsDependencies: ServerStatsScreenDependencies
    let terminalSecurityActions: TerminalSecurityActions
    let serverFormDependencies: ServerFormDependencies
    let voiceInputRuntimeStore: VoiceInputRuntimeStore
    let server: Server
    #if os(iOS)
    @Binding var isZenModeEnabled: Bool
    let isSidebarVisible: Bool
    let onToggleSidebar: () -> Void
    #endif
    let onOpenSettings: (() -> Void)?
    let onLeaveRoute: (() -> Void)?
    let onDisconnectRoute: (() -> Void)?
    let canOpenSessions: Bool
    let onSessionCommand: ((TerminalSessionCommand) -> Void)?

    @EnvironmentObject var ghosttyApp: GhosttyRuntime
    @EnvironmentObject var storeManager: StoreManager
    @EnvironmentObject var terminalThemeManager: TerminalThemeManager
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject var viewTabConfig: ViewTabConfigurationManager
    #if os(iOS)
    @Environment(\.scenePhase) var scenePhase
    @EnvironmentObject var floatingControlPreferencesStore:
        TerminalFloatingControlPreferencesStore
    #endif

    /// Disconnect confirmation
    @State var showingDisconnectConfirmation = false
    /// Confirmation before closing the focused split pane via a command/panel
    /// (the in-pane close button has its own confirmation in TerminalTabView).
    @State var showingPaneCloseConfirmation = false
    @State var serverFormIntent: ServerFormIntent?

    /// Tab limit alert
    @State var showingTabLimitAlert = false
    @State var showingFileTabLimitAlert = false
    @State var showingSplitPaneUpgradeAlert = false
    #if os(macOS)
    @AppStorage(SessionTabOrder.defaultsKey) var sessionTabOrder = SessionTabOrder()
    @StateObject var macPaneCloseAnimator = MacTerminalPaneCloseAnimator()
    @Environment(\.accessibilityReduceMotion) var accessibilityReduceMotion
    #endif
    #if os(iOS)
    @State var showingZenPanel = false
    @State var isFloatingControlShownInZen = true
    #endif

    #if os(macOS)
    init(
        tabManager: TerminalTabManager,
        terminalToolbarProjection: TerminalServerToolbarProjection,
        fileTabManager: RemoteFileTabManager,
        statsTabManager: StatsTabManager,
        serverManager: ServerManager,
        fileBrowser: RemoteFileBrowserStore,
        makeLocalDiscoveryManager: @escaping LocalSSHDiscoveryManagerFactory,
        statsDependencies: ServerStatsScreenDependencies,
        terminalSecurityActions: TerminalSecurityActions,
        serverFormDependencies: ServerFormDependencies,
        voiceInputRuntimeStore: VoiceInputRuntimeStore,
        server: Server,
        onOpenSettings: (() -> Void)?,
        onLeaveRoute: (() -> Void)?,
        onDisconnectRoute: (() -> Void)?,
        canOpenSessions: Bool = false,
        onSessionCommand: ((TerminalSessionCommand) -> Void)? = nil
    ) {
        self.tabManager = tabManager
        self.terminalToolbarProjection = terminalToolbarProjection
        _terminalContent = ObservedObject(wrappedValue: terminalToolbarProjection.content)
        _remoteSessionCoordinator = ObservedObject(wrappedValue: tabManager.remoteSessionCoordinator)
        self.fileTabManager = fileTabManager
        self.statsTabManager = statsTabManager
        self.serverManager = serverManager
        self.fileBrowser = fileBrowser
        self.makeLocalDiscoveryManager = makeLocalDiscoveryManager
        self.statsDependencies = statsDependencies
        self.terminalSecurityActions = terminalSecurityActions
        self.serverFormDependencies = serverFormDependencies
        self.voiceInputRuntimeStore = voiceInputRuntimeStore
        self.server = server
        self.onOpenSettings = onOpenSettings
        self.onLeaveRoute = onLeaveRoute
        self.onDisconnectRoute = onDisconnectRoute
        self.canOpenSessions = canOpenSessions
        self.onSessionCommand = onSessionCommand
    }
    #else
    init(
        tabManager: TerminalTabManager,
        terminalToolbarProjection: TerminalServerToolbarProjection,
        fileTabManager: RemoteFileTabManager,
        serverManager: ServerManager,
        fileBrowser: RemoteFileBrowserStore,
        makeLocalDiscoveryManager: @escaping LocalSSHDiscoveryManagerFactory,
        statsDependencies: ServerStatsScreenDependencies,
        terminalSecurityActions: TerminalSecurityActions,
        serverFormDependencies: ServerFormDependencies,
        voiceInputRuntimeStore: VoiceInputRuntimeStore,
        server: Server,
        isZenModeEnabled: Binding<Bool>,
        isSidebarVisible: Bool,
        onToggleSidebar: @escaping () -> Void,
        onOpenSettings: (() -> Void)?,
        onLeaveRoute: (() -> Void)?,
        onDisconnectRoute: (() -> Void)?,
        canOpenSessions: Bool = false,
        onSessionCommand: ((TerminalSessionCommand) -> Void)? = nil
    ) {
        self.tabManager = tabManager
        self.terminalToolbarProjection = terminalToolbarProjection
        _terminalContent = ObservedObject(wrappedValue: terminalToolbarProjection.content)
        _remoteSessionCoordinator = ObservedObject(wrappedValue: tabManager.remoteSessionCoordinator)
        self.fileTabManager = fileTabManager
        self.serverManager = serverManager
        self.fileBrowser = fileBrowser
        self.makeLocalDiscoveryManager = makeLocalDiscoveryManager
        self.statsDependencies = statsDependencies
        self.terminalSecurityActions = terminalSecurityActions
        self.serverFormDependencies = serverFormDependencies
        self.voiceInputRuntimeStore = voiceInputRuntimeStore
        self.server = server
        _isZenModeEnabled = isZenModeEnabled
        self.isSidebarVisible = isSidebarVisible
        self.onToggleSidebar = onToggleSidebar
        self.onOpenSettings = onOpenSettings
        self.onLeaveRoute = onLeaveRoute
        self.onDisconnectRoute = onDisconnectRoute
        self.canOpenSessions = canOpenSessions
        self.onSessionCommand = onSessionCommand
    }
    #endif

    var availableTabs: ConnectionViewTabConfiguration {
        viewTabConfig.configuration.forConnection(server.connectionMode)
    }

    /// Selected view type - persisted per server
    var selectedView: ConnectionViewTabID {
        #if os(macOS)
        guard server.connectionMode.supportsSSHServices else { return .terminal }
        if let stored = terminalContent.state.selectedView, hasOpenTab(for: stored) {
            return stored
        }
        if !serverTabs.isEmpty { return .terminal }
        if !serverFileTabs.isEmpty { return .files }
        if statsTabManager.hasOpenTab(for: server.id) { return .stats }
        return terminalContent.state.selectedView ?? viewTabConfig.configuration.defaultTab
        #else
        availableTabs.effectiveView(
            for: terminalContent.state.selectedView
        )
        #endif
    }

    #if os(macOS)
    private func hasOpenTab(for view: ConnectionViewTabID) -> Bool {
        switch view {
        case .terminal:
            return !serverTabs.isEmpty
        case .files:
            return !serverFileTabs.isEmpty
        case .stats:
            return statsTabManager.hasOpenTab(for: server.id)
        }
    }
    #endif

    var visibleViewTabs: [ConnectionViewTabID] {
        availableTabs.orderedVisibleTabs
    }

    var shouldShowViewPicker: Bool {
        visibleViewTabs.count > 1
    }

    var terminalAppearance: TerminalColorAppearance {
        colorScheme == .dark ? .dark : .light
    }

    var terminalAppearanceSnapshot: TerminalAppearanceSnapshot {
        terminalThemeManager.appearanceSnapshot(for: terminalAppearance)
    }

    var selectedViewBinding: Binding<ConnectionViewTabID> {
        Binding(
            get: {
                availableTabs.effectiveView(
                    for: terminalContent.state.selectedView
                )
            },
            set: { newValue in
                let current = availableTabs.effectiveView(
                    for: tabManager.connectionViewSelections.selection(for: server.id)
                )
                guard current != newValue else { return }
                DispatchQueue.main.async {
                    tabManager.sessionState.selectView(
                        availableTabs.effectiveView(for: newValue),
                        for: server.id
                    )
                }
            }
        )
    }

    /// Tabs for THIS server only
    var serverTabs: [TerminalTab] {
        terminalContent.state.tabs
    }

    /// Effective selected tab ID for this server.
    var selectedTabId: UUID? {
        if let selectedId = terminalContent.state.selectedTabId,
           serverTabs.contains(where: { $0.id == selectedId }) {
            return selectedId
        }
        return serverTabs.first?.id
    }

    var selectedTabIdBinding: Binding<UUID?> {
        Binding(
            get: { selectedTabId },
            set: { newValue in
                let validId = newValue.flatMap { requestedId in
                    serverTabs.contains(where: { $0.id == requestedId }) ? requestedId : serverTabs.first?.id
                }
                guard tabManager.sessionState.selectedTabId(for: server.id) != validId else { return }
                tabManager.sessionState.selectTab(validId, for: server.id)
            }
        )
    }

    /// Currently selected tab
    var selectedTab: TerminalTab? {
        guard let id = selectedTabId else { return serverTabs.first }
        return serverTabs.first { $0.id == id } ?? serverTabs.first
    }

    var serverFileTabs: [RemoteFileTab] {
        fileTabManager.tabs(for: server.id)
    }

    var selectedFileTabId: UUID? {
        fileTabManager.selectedTab(for: server.id)?.id
    }

    var selectedFileTabIdBinding: Binding<UUID?> {
        Binding(
            get: { selectedFileTabId },
            set: { newValue in
                guard let newValue,
                      let tab = serverFileTabs.first(where: { $0.id == newValue }) else {
                    return
                }
                DispatchQueue.main.async {
                    fileTabManager.selectTab(tab)
                }
            }
        )
    }

    var selectedFileTab: RemoteFileTab? {
        fileTabManager.selectedTab(for: server.id)
    }

    var remoteSessionAttachPromptBinding: Binding<RemoteSessionAttachPrompt?> {
        Binding(
            get: {
                guard let prompt = remoteSessionCoordinator.attachPrompt else { return nil }
                guard tabManager.sessionState.paneState(for: prompt.paneId)?.serverId == server.id else { return nil }
                return prompt
            },
            set: { newValue in
                guard newValue == nil,
                      let prompt = remoteSessionCoordinator.attachPrompt else { return }
                guard tabManager.sessionState.paneState(for: prompt.paneId)?.serverId == server.id else { return }
                remoteSessionCoordinator.cancelPrompt(requestID: prompt.id)
            }
        )
    }

    var liveTerminalBackgroundColor: Color {
        Color.fromHex(terminalAppearanceSnapshot.activeTheme.palette.backgroundHex)
    }
}
