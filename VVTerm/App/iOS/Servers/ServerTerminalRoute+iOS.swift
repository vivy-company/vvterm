//
//  ServerTerminalRoute+iOS.swift
//  VVTerm
//

import SwiftUI

#if os(iOS)
import UIKit

// MARK: - Server Terminal Route

struct ServerTerminalRoute: View {
    enum PresentedRouteSheet: Hashable, Identifiable {
        case settings
        case sessions

        var id: Self { self }
    }

    let tabManager: TerminalTabManager
    @ObservedObject var serverManager: ServerManager
    @ObservedObject var fileTabs: RemoteFileTabManager
    let fileBrowser: RemoteFileBrowserStore
    let statsDependencies: ServerStatsScreenDependencies
    let terminalSecurityActions: TerminalSecurityActions
    let serverFormDependencies: ServerFormDependencies
    let voiceModelManagers: VoiceSettingsModelManagerOwner
    let voiceInputRuntimeStore: VoiceInputRuntimeStore
    let route: ServerTerminalNavigationRoute
    let onToggleSidebar: (() -> Void)?
    let onSessionServerSelected: ((Server) -> Void)?
    let onBack: () -> Void
    let makeLocalDiscoveryManager: LocalSSHDiscoveryManagerFactory

    let keyboardCoordinator: TerminalKeyboardCoordinator
    @StateObject private var toolbarProjection: TerminalServerToolbarProjection
    @EnvironmentObject private var viewTabConfig: ViewTabConfigurationManager
    @EnvironmentObject var appLockManager: AppLockManager
    @EnvironmentObject var screenAwakeCoordinator: TerminalScreenAwakeCoordinator
    @EnvironmentObject var storeManager: StoreManager

    @State private(set) var isRouteVisible = false
    @State private(set) var screenAwakeRequestID = UUID()
    @State var presentedRouteSheet: PresentedRouteSheet?
    @State var isTerminalChildModalPresented = false
    @State var showingTabLimitAlert = false
    @State var showingFileTabLimitAlert = false
    @SceneStorage("vvterm.zenMode.ios") var isZenModeEnabled = false
    @AppStorage(PrivacyModeSettings.enabledKey) var privacyModeEnabled = false
    @AppStorage(TerminalDefaults.keepScreenAwakeKey) var keepScreenAwakeEnabled = TerminalDefaults.defaultKeepScreenAwake
    @Environment(\.scenePhase) var scenePhase

    init(
        tabManager: TerminalTabManager,
        serverManager: ServerManager,
        fileTabs: RemoteFileTabManager,
        fileBrowser: RemoteFileBrowserStore,
        statsDependencies: ServerStatsScreenDependencies,
        terminalSecurityActions: TerminalSecurityActions,
        serverFormDependencies: ServerFormDependencies,
        voiceModelManagers: VoiceSettingsModelManagerOwner,
        voiceInputRuntimeStore: VoiceInputRuntimeStore,
        route: ServerTerminalNavigationRoute,
        makeLocalDiscoveryManager: @escaping LocalSSHDiscoveryManagerFactory,
        onToggleSidebar: (() -> Void)? = nil,
        onSessionServerSelected: ((Server) -> Void)? = nil,
        onBack: @escaping () -> Void
    ) {
        self.tabManager = tabManager
        self.serverManager = serverManager
        self.fileTabs = fileTabs
        self.fileBrowser = fileBrowser
        self.statsDependencies = statsDependencies
        self.terminalSecurityActions = terminalSecurityActions
        self.serverFormDependencies = serverFormDependencies
        self.voiceModelManagers = voiceModelManagers
        self.voiceInputRuntimeStore = voiceInputRuntimeStore
        self.route = route
        self.makeLocalDiscoveryManager = makeLocalDiscoveryManager
        self.onToggleSidebar = onToggleSidebar
        self.onSessionServerSelected = onSessionServerSelected
        self.onBack = onBack
        self.keyboardCoordinator = tabManager.keyboardCoordinator
        let toolbarProjection = TerminalServerToolbarProjection(
            serverId: route.serverId,
            tabManager: tabManager
        )
        self._toolbarProjection = StateObject(wrappedValue: toolbarProjection)
    }

    private var terminalContent: TerminalServerContentProjection {
        toolbarProjection.content
    }

    private var floatingControls: TerminalServerFloatingControlProjection {
        toolbarProjection.floatingControls
    }

    var selectedServer: Server? {
        if let server = serverManager.servers.first(where: { $0.id == route.serverId }) {
            return server
        }
        return route.connectingServer
    }

    var availableTabs: ConnectionViewTabConfiguration {
        guard let selectedServer else { return viewTabConfig.configuration }
        return viewTabConfig.configuration.forConnection(selectedServer.connectionMode)
    }

    var selectedView: ConnectionViewTabID {
        availableTabs.effectiveView(for: selectedServer == nil ? nil : terminalContent.state.selectedView)
    }

    var selectedTab: TerminalTab? {
        guard let selectedTabId = terminalContent.state.selectedTabId else { return nil }
        return terminalContent.state.tabs.first { $0.id == selectedTabId }
    }

    var selectedFileTab: RemoteFileTab? {
        guard let server = selectedServer else { return nil }
        return fileTabs.selectedTab(for: server.id)
    }

    var focusedTerminal: GhosttyTerminalView? {
        guard let paneId = selectedTab?.focusedPaneId else { return nil }
        return tabManager.terminalSurfaceStore.ghosttySurface(for: paneId)
    }

    var focusedPaneId: UUID? {
        selectedTab?.focusedPaneId
    }

    private var canEnterZenMode: Bool {
        TerminalZenModePolicy.canEnter(
            isTerminalSelected: selectedView == .terminal,
            hasActiveTerminal: selectedTab != nil
        )
    }

    var hasNavigationContext: Bool {
        route.isConnecting
            || (selectedServer != nil && selectedView == .stats && !availableTabs.visibleTabs.contains(.terminal))
            || !terminalContent.state.tabs.isEmpty
            || !fileTabs.tabs(for: route.serverId).isEmpty
    }

    var isFocusedTerminalFindNavigatorVisible: Bool {
        floatingControls.state.findNavigatorIsVisible
    }

    var body: some View {
        #if DEBUG
        let _ = TerminalRouteUITestRenderProbe.recordUpdate()
        #endif
        content
            .navigationTitle("")
            .navigationBarBackButtonHidden(true)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { navigationToolbar }
            .toolbar(isZenModeEnabled ? .hidden : .visible, for: .navigationBar)
            .toolbar(isZenModeEnabled ? .hidden : .automatic, for: .bottomBar)
            .limitReachedAlert(.tabs, isPresented: $showingTabLimitAlert)
            .limitReachedAlert(.fileTabs, isPresented: $showingFileTabLimitAlert)
            .sheet(item: $presentedRouteSheet, onDismiss: updateTerminalRouteActivation) { sheet in
                switch sheet {
                case .sessions:
                    SessionsScreen(serverManager: serverManager, tabManager: tabManager,
                                   fileTabs: fileTabs, fileBrowser: fileBrowser, selectedServerID: route.serverId) { server in
                        presentedRouteSheet = nil
                        onSessionServerSelected?(server)
                    }
                case .settings:
                    SettingsView(
                        statsPreferencesStore: statsDependencies.preferencesStore,
                        voiceModelManagers: voiceModelManagers,
                        remoteSessionBackends: tabManager.remoteSessionCoordinator.backendMetadata
                    )
                        .modifier(AppearanceModifier())
                        .adaptiveSoftScrollEdges()

                }
            }
            .onAppear {
                isRouteVisible = true
                dismissIfContextEnded()
                reconcileZenMode()
                updateTerminalRouteActivation()
            }
            .onDisappear {
                isRouteVisible = false
                tabManager.reconnectCoordinator.invalidatePreparations(forServer: route.serverId)
                keyboardCoordinator.setViewActive(false)
                keyboardCoordinator.setActivePane(nil)
                screenAwakeCoordinator.update(isRequested: false, for: screenAwakeRequestID)
            }
            .onChange(of: selectedView) { newValue in
                if newValue != .terminal {
                    clearPendingVoiceReturnForFocusedPane()
                }
                reconcileZenMode()
                updateTerminalRouteActivation()
            }
            .onChange(of: selectedTab?.id) { _ in
                reconcileZenMode()
                updateTerminalRouteActivation()
            }
            .onChange(of: focusedPaneId) { _ in
                updateTerminalRouteActivation()
            }
            .onReceive(tabManager.terminalSurfaceStore.changes) { _ in
                updateTerminalRouteActivation()
            }
            .onChange(of: terminalContent.state.tabs) { _ in
                dismissIfContextEnded()
                reconcileZenMode()
                updateTerminalRouteActivation()
            }
            .onChange(of: fileTabs.tabsByServer) { _ in
                dismissIfContextEnded()
                updateTerminalRouteActivation()
            }
            .onChange(of: scenePhase) { _ in
                updateTerminalRouteActivation()
            }
            .onChange(of: isContentObscured) { _ in
                updateTerminalRouteActivation()
            }
            .onChange(of: keepScreenAwakeEnabled) { _ in
                updateTerminalRouteActivation()
            }
            .onPreferenceChange(TerminalRouteModalPresentationPreferenceKey.self) {
                updateTerminalChildModalPresentation($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { notification in
                handleSceneDidActivate(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { notification in
                handleSceneWillDeactivate(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIWindow.didBecomeKeyNotification)) { notification in
                handleTerminalWindowKeyChange(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIWindow.didResignKeyNotification)) { notification in
                handleTerminalWindowKeyChange(notification)
            }
            .onChange(of: isFocusedTerminalFindNavigatorVisible) { _ in
                updateTerminalRouteActivation()
            }
    }

    @ViewBuilder
    private var content: some View {
        if route.isConnecting {
            connectingStateView(serverName: route.connectingServer?.name ?? String(localized: "Server"))
        } else if let server = selectedServer {
            ConnectionTerminalContainer(
                tabManager: tabManager,
                terminalToolbarProjection: toolbarProjection,
                fileTabManager: fileTabs,
                serverManager: serverManager,
                fileBrowser: fileBrowser,
                makeLocalDiscoveryManager: makeLocalDiscoveryManager,
                statsDependencies: statsDependencies,
                terminalSecurityActions: terminalSecurityActions,
                serverFormDependencies: serverFormDependencies,
                voiceInputRuntimeStore: voiceInputRuntimeStore,
                server: server,
                isZenModeEnabled: $isZenModeEnabled,
                isSidebarVisible: false,
                onToggleSidebar: {},
                onOpenSettings: { presentRouteSheet(.settings) },
                onLeaveRoute: leaveRoute,
                onDisconnectRoute: { disconnect(server) },
                canOpenSessions: onSessionServerSelected != nil,
                onSessionCommand: performSessionCommand
            )
        } else {
            TerminalEmptyStateView(server: nil) {
                leaveRoute()
            }
        }
    }

    @ToolbarContentBuilder
    private var navigationToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            if let onToggleSidebar {
                Button(action: onToggleSidebar) { Image(systemName: "sidebar.left") }
                    .accessibilityLabel("Sidebar")
                    .accessibilityIdentifier("vvterm.sidebar.toggle")
                    .keyboardShortcut("s", modifiers: [.control, .command])
            } else {
                Button { leaveRoute() } label: { Image(systemName: "chevron.left") }
                    .accessibilityIdentifier("vvterm.terminal.back")
            }
        }

        if let server = selectedServer, availableTabs.orderedVisibleTabs.count > 1 {
            if #available(iOS 27.1, *) {
                ConnectionViewPickerToolbar(
                    selection: selectedViewBinding(for: server.id),
                    tabs: availableTabs.orderedVisibleTabs
                )
            } else {
                ToolbarItem(placement: .principal) {
                    ConnectionViewSegmentedPicker(
                        selection: selectedViewBinding(for: server.id),
                        tabs: availableTabs.orderedVisibleTabs
                    )
                    .fixedSize()
                }
            }
        }

        if #available(iOS 27.1, *) {
            AdaptiveActionsToolbar { connectionActions }
        } else {
            ToolbarItemGroup(placement: .navigationBarTrailing) { connectionActions }
        }
    }

    @ViewBuilder
    private var connectionActions: some View {
        if let server = selectedServer, selectedView == .terminal {
            Button {
                openNewTab(for: server)
            } label: {
                Image(systemName: "plus")
            }
        }

        if let server = selectedServer, selectedView == .files {
            Button {
                openNewFileTab(for: server)
            } label: {
                Image(systemName: "plus")
            }
        }

        if selectedView != .files || selectedFileTab == nil {
            Menu {
                if let server = selectedServer, selectedView == .terminal,
                   tabManager.remoteSessionCoordinator.usesRex(for: server) {
                    Button {
                        openNewTab(for: server, browseRex: true)
                    } label: {
                        Label("Browse Rex Sessions…", image: "RemoteSessionBackend-rex")
                    }
                    .accessibilityIdentifier("vvterm.terminal.browseRex")
                }
                TerminalSessionMenuActions(
                    style: .menu,
                    isTerminalSelected: selectedServer != nil && selectedView == .terminal,
                    zenMode: canEnterZenMode ? (isZenModeEnabled ? .active : .inactive) : .unavailable,
                    composer: focusedPaneId.map {
                        tabManager.richPasteRuntimeStore.runtime(for: $0, tabManager: tabManager).composer
                    },
                    canOpenSessions: onSessionServerSelected != nil,
                    canDisconnect: selectedServer != nil,
                    perform: performSessionCommand
                )
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityIdentifier("vvterm.terminal.moreMenu")
        }
    }
}
#endif
