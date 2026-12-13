//
//  iOSContentView.swift
//  VVTerm
//

import SwiftUI
import StoreKit
#if os(iOS)
struct iOSContentView: View {
    /// Keeps one tab-open operation alive if its navigation route is popped and retried.
    private struct PendingConnection {
        let operationID: UUID
        let task: Task<Bool, Error>
    }

    let fileTabs: RemoteFileTabManager
    let fileBrowser: RemoteFileBrowserStore
    let statsDependencies: ServerStatsScreenDependencies
    let terminalSecurityActions: TerminalSecurityActions
    let serverFormDependencies: ServerFormDependencies
    let voiceModelManagers: VoiceSettingsModelManagerOwner
    let voiceInputRuntimeStore: VoiceInputRuntimeStore
    let hostedEnvironment: iOSHostedEnvironment
    private let makeLocalDiscoveryManager: LocalSSHDiscoveryManagerFactory
    @ObservedObject private var serverManager: ServerManager
    private let serverWakeCoordinator: ServerWakeCoordinator
    @ObservedObject private var engagementTracker: EngagementTracker
    private let tabManager: TerminalTabManager
    @EnvironmentObject private var viewTabConfig: ViewTabConfigurationManager
    @Environment(\.requestReview) private var requestReview
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.locale) private var locale
    @Environment(\.privacyModeEnabled) private var privacyModeEnabled

    @State private var selectedWorkspace: Workspace?
    @State private var selectedEnvironment: ServerEnvironment?
    @State private var terminalRoute: ServerTerminalNavigationRoute?
    @State private var pendingConnections: [UUID: PendingConnection] = [:]
    @State private var showingTabLimitAlert = false
    @State private var lockedServerName: String?

    init(
        serverManager: ServerManager,
        serverWakeCoordinator: ServerWakeCoordinator,
        engagementTracker: EngagementTracker,
        tabManager: TerminalTabManager,
        fileTabs: RemoteFileTabManager,
        fileBrowser: RemoteFileBrowserStore,
        statsDependencies: ServerStatsScreenDependencies,
        terminalSecurityActions: TerminalSecurityActions,
        serverFormDependencies: ServerFormDependencies,
        voiceModelManagers: VoiceSettingsModelManagerOwner,
        voiceInputRuntimeStore: VoiceInputRuntimeStore,
        hostedEnvironment: iOSHostedEnvironment,
        makeLocalDiscoveryManager: @escaping LocalSSHDiscoveryManagerFactory
    ) {
        _serverManager = ObservedObject(wrappedValue: serverManager)
        self.serverWakeCoordinator = serverWakeCoordinator
        _engagementTracker = ObservedObject(wrappedValue: engagementTracker)
        self.tabManager = tabManager
        self.fileTabs = fileTabs
        self.fileBrowser = fileBrowser
        self.statsDependencies = statsDependencies
        self.terminalSecurityActions = terminalSecurityActions
        self.serverFormDependencies = serverFormDependencies
        self.voiceModelManagers = voiceModelManagers
        self.voiceInputRuntimeStore = voiceInputRuntimeStore
        self.hostedEnvironment = hostedEnvironment
        self.makeLocalDiscoveryManager = makeLocalDiscoveryManager
    }

    private var usesAdaptiveNavigation: Bool {
        // Keep one native navigation owner as a Duo changes display and width.
        if #available(iOS 27.1, *) { return true }
        return UIDevice.current.userInterfaceIdiom == .pad
    }

    private var terminalPresentation: Binding<Bool> {
        Binding(
            get: { terminalRoute != nil },
            set: { isPresented in
                if !isPresented {
                    terminalRoute = nil
                }
            }
        )
    }

    private func serverList(isSidebar: Bool = false, onSelection: @escaping () -> Void) -> some View {
        ServerListScreen(
            serverManager: serverManager,
            tabManager: tabManager,
            fileTabs: fileTabs,
            fileBrowser: fileBrowser,
            statsDependencies: statsDependencies,
            serverFormDependencies: serverFormDependencies,
            serverWakeCoordinator: serverWakeCoordinator,
            voiceModelManagers: voiceModelManagers,
            makeLocalDiscoveryManager: makeLocalDiscoveryManager,
            selectedWorkspace: $selectedWorkspace,
            selectedEnvironment: $selectedEnvironment,
            selectedServerID: terminalRoute?.serverId,
            isSidebar: isSidebar,
            onServerSelected: { server in
                beginConnection(to: server)
                onSelection()
            },
            onActiveConnectionSelected: { server in
                terminalRoute = .active(serverId: server.id)
                onSelection()
            }
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            ServerLocalStorageNotice(serverManager: serverManager)
        }
    }
    @ViewBuilder
    private func terminalDestination(onToggleSidebar: (() -> Void)? = nil) -> some View {
        if let terminalRoute {
            ServerTerminalRoute(
                tabManager: tabManager,
                serverManager: serverManager,
                fileTabs: fileTabs,
                fileBrowser: fileBrowser,
                statsDependencies: statsDependencies,
                terminalSecurityActions: terminalSecurityActions,
                serverFormDependencies: serverFormDependencies,
                voiceModelManagers: voiceModelManagers,
                voiceInputRuntimeStore: voiceInputRuntimeStore,
                route: terminalRoute,
                makeLocalDiscoveryManager: makeLocalDiscoveryManager,
                onToggleSidebar: onToggleSidebar,
                onSessionServerSelected: { self.terminalRoute = .active(serverId: $0.id) },
                onBack: { self.terminalRoute = nil }
            )
            .id(terminalRoute.serverId)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "terminal").font(.largeTitle).foregroundStyle(.secondary)
                Text("Choose a server from the sidebar to connect").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar {
                if let onToggleSidebar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(action: onToggleSidebar) { Label("Sidebar", systemImage: "sidebar.left") }
                            .accessibilityIdentifier("vvterm.sidebar.toggle")
                    }
                }
            }
        }
    }

    private var navigationContent: some View {
        Group {
            if usesAdaptiveNavigation {
                GeometryReader { geometry in
                    let singleColumn = ServerNavigationLayoutPolicy.prefersSingleColumn(
                        availableWidth: geometry.size.width,
                        isPhone: UIDevice.current.userInterfaceIdiom == .phone,
                        hasRegularWidth: horizontalSizeClass == .regular
                    )
                    AdaptiveServerNavigation(
                        hasSelection: terminalRoute != nil, prefersSingleColumn: singleColumn
                    ) { showDetail in
                        hostedEnvironment.apply(
                            to: serverList(isSidebar: !singleColumn, onSelection: showDetail),
                            locale: locale,
                            privacyModeEnabled: privacyModeEnabled
                        )
                    } detail: { toggleSidebar in
                        hostedEnvironment.apply(
                            to: terminalDestination(onToggleSidebar: singleColumn ? nil : toggleSidebar),
                            locale: locale,
                            privacyModeEnabled: privacyModeEnabled
                        )
                    }
                }
                // Each hosted column owns its keyboard layout. Keep the native
                // columns full-height so their backgrounds also cover the area
                // behind the keyboard and its rounded corners.
                .ignoresSafeArea()
            } else {
                NavigationStack {
                    serverList(onSelection: {})
                        .navigationDestination(isPresented: terminalPresentation) {
                            terminalDestination()
                        }
                }
            }
        }
        .modifier(ServerWidgetNavigation(
            actions: SessionListActions(tabManager: tabManager, fileTabs: fileTabs, fileBrowser: fileBrowser),
            onOpen: showServer,
            onLocked: { lockedServerName = $0.name },
            onLimit: { showingTabLimitAlert = true }
        ))
        .modifier(TerminalNotificationNavigationModifier { server in
            guard let server else {
                terminalRoute = nil
                return
            }
            showServer(server)
        })
        .navigationBarAppearance(backgroundColor: .clear, isTranslucent: true, shadowColor: .clear)
        .adaptiveSoftScrollEdges()
        .onAppear {
            reconcileWorkspaceSelection(serverManager.workspaces)
        }
        .onChange(of: serverManager.workspaces) { workspaces in
            reconcileWorkspaceSelection(workspaces)
        }
        .onChange(of: selectedWorkspace?.id) { _ in
            selectedEnvironment = WorkspaceSelectionPolicy.environment(
                current: selectedEnvironment,
                workspace: selectedWorkspace
            )
        }
        .limitReachedAlert(.tabs, isPresented: $showingTabLimitAlert)
        .onChange(of: terminalRoute?.serverId) { serverId in
            if serverId == nil {
                engagementTracker.noteTerminalSessionEnded(
                    otherTerminalsActive: false
                )
            }
        }
        .onChange(of: engagementTracker.reviewRequestToken) { _ in
            requestReview()
        }
        .lockedItemAlert(
            .server,
            itemName: lockedServerName ?? "",
            isPresented: Binding(
                get: { lockedServerName != nil },
                set: { if !$0 { lockedServerName = nil } }
            )
        )
    }

    var body: some View {
        ServerWakeNoticeHost(coordinator: serverWakeCoordinator) {
            navigationContent
        }
    }

    private func reconcileWorkspaceSelection(_ workspaces: [Workspace]) {
        selectedWorkspace = WorkspaceSelectionPolicy.workspace(
            current: selectedWorkspace,
            available: workspaces
        )
        selectedEnvironment = WorkspaceSelectionPolicy.environment(
            current: selectedEnvironment,
            workspace: selectedWorkspace
        )
    }

    private func showServer(_ server: Server) {
        selectedWorkspace = serverManager.workspace(withId: server.workspaceId)
        selectedEnvironment = server.environment
        terminalRoute = .active(serverId: server.id)
    }

    private func beginConnection(to server: Server) {
        if usesAdaptiveNavigation {
            if !tabManager.sessionState.tabs(for: server.id).isEmpty || !fileTabs.tabs(for: server.id).isEmpty {
                terminalRoute = .active(serverId: server.id)
                return
            }
            guard terminalRoute?.serverId != server.id else { return }
        } else {
            guard terminalRoute == nil else { return }
        }

        let attemptID = UUID()
        terminalRoute = .connecting(server: server, attemptID: attemptID)
        let pendingConnection = pendingConnection(for: server)

        Task {
            defer {
                finishPendingConnection(pendingConnection, for: server.id)
            }

            do {
                guard try await pendingConnection.task.value else { throw CancellationError() }
                guard resolveConnection(for: attemptID, as: .succeeded) else {
                    return
                }
                let tabs = viewTabConfig.configuration.forConnection(server.connectionMode)
                tabManager.sessionState.selectView(tabs.effectiveDefaultTab, for: server.id)
            } catch is SessionListActions.OpenError {
                if resolveConnection(for: attemptID, as: .failed) { showingTabLimitAlert = true }
            } catch {
                guard resolveConnection(for: attemptID, as: .failed) else { return }
                guard let error = error as? VVTermError else { return }
                switch error {
                case .proRequired:
                    showingTabLimitAlert = true
                case .serverLocked(let name):
                    lockedServerName = name
                default:
                    break
                }
            }
        }
    }

    @discardableResult
    private func resolveConnection(
        for attemptID: UUID,
        as resolution: ServerTerminalNavigationRoute.ConnectionResolution
    ) -> Bool {
        guard let terminalRoute,
              terminalRoute.connectionAttemptID == attemptID else {
            return false
        }
        self.terminalRoute = terminalRoute.resolvingConnection(
            for: attemptID,
            as: resolution
        )
        return true
    }

    private func pendingConnection(for server: Server) -> PendingConnection {
        if let pendingConnection = pendingConnections[server.id] {
            return pendingConnection
        }

        let pendingConnection = PendingConnection(
            operationID: UUID(),
            task: Task {
                let tabs = viewTabConfig.configuration.forConnection(server.connectionMode)
                let view = tabs.effectiveView(for: .terminal)
                return try await SessionListActions(
                    tabManager: tabManager, fileTabs: fileTabs, fileBrowser: fileBrowser
                ).perform(
                    .open(server.id, view), for: server, appLock: hostedEnvironment.appLockManager,
                    store: hostedEnvironment.storeManager, servers: serverManager
                )
            }
        )
        pendingConnections[server.id] = pendingConnection
        return pendingConnection
    }

    private func finishPendingConnection(
        _ pendingConnection: PendingConnection,
        for serverID: UUID
    ) {
        guard let currentConnection = pendingConnections[serverID],
              currentConnection.operationID == pendingConnection.operationID else {
            return
        }
        pendingConnections.removeValue(forKey: serverID)
    }
}

#endif
