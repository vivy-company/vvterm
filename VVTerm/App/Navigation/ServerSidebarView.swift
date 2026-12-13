#if os(macOS)
import SwiftUI

// MARK: - Server Sidebar View (macOS)

struct ServerSidebarView: View {
    let serverManager: ServerManager
    let serverFormDependencies: ServerFormDependencies
    let makeLocalDiscoveryManager: LocalSSHDiscoveryManagerFactory
    @ObservedObject var stateStore: ServerStateStore
    @ObservedObject private var workspaceSelectionStore: WorkspaceSelectionStore
    @Binding var selectedWorkspace: Workspace?
    @Binding var selectedServer: Server?

    @EnvironmentObject var storeManager: StoreManager
    @EnvironmentObject var appLockManager: AppLockManager
    let connectToServer: (Server) -> Void
    private let fileTabs: RemoteFileTabManager
    private let fileBrowser: RemoteFileBrowserStore
    private let statsTabs: StatsTabManager
    private let statsRuntimeStore: ServerStatsRuntimeStore
    private let tabManager: TerminalTabManager
    @ObservedObject var terminalNavigation: TerminalSessionNavigationProjection
    let serverWakeCoordinator: ServerWakeCoordinator
    @EnvironmentObject private var commandBridge: MacShellCommandBridge
    @EnvironmentObject var windowChrome: MacWindowChromeState

    @State var showingCreateWorkspace = false
    @State var localDiscoveryPresentation: LocalDeviceDiscoveryPresentation?
    @State var showingProUpgrade = false
    @AppStorage("sidebarUpgradeBannerDismissed") var upgradeBannerDismissed = false
    @State var showingEnvironmentFilters = false
    @State var showingCreateEnvironment = false
    @State var showingCustomEnvironmentAlert = false
    @State var editingEnvironment: ServerEnvironment?
    @State var environmentToDelete: ServerEnvironment?
    @State private var environmentDeletionError: String?
    @State var searchText = ""
    @State var serverFormIntent: ServerFormIntent?
    @State var serverToMove: Server?
    @State var lockedServerAlert: Server?
    @State var queuedDiscoveryPrefill: ServerFormPrefill?

    init(
        serverManager: ServerManager,
        tabManager: TerminalTabManager,
        fileTabs: RemoteFileTabManager,
        fileBrowser: RemoteFileBrowserStore,
        statsTabs: StatsTabManager,
        statsRuntimeStore: ServerStatsRuntimeStore,
        terminalNavigation: TerminalSessionNavigationProjection,
        serverWakeCoordinator: ServerWakeCoordinator,
        serverFormDependencies: ServerFormDependencies,
        workspaceSelectionStore: WorkspaceSelectionStore,
        makeLocalDiscoveryManager: @escaping LocalSSHDiscoveryManagerFactory,
        selectedWorkspace: Binding<Workspace?>,
        selectedServer: Binding<Server?>,
        connectToServer: @escaping (Server) -> Void
    ) {
        self.serverManager = serverManager
        self.serverFormDependencies = serverFormDependencies
        self.makeLocalDiscoveryManager = makeLocalDiscoveryManager
        _stateStore = ObservedObject(wrappedValue: serverManager.stateStore)
        _workspaceSelectionStore = ObservedObject(
            wrappedValue: workspaceSelectionStore
        )
        self.fileTabs = fileTabs
        self.fileBrowser = fileBrowser
        self.statsTabs = statsTabs
        self.statsRuntimeStore = statsRuntimeStore
        self.tabManager = tabManager
        _terminalNavigation = ObservedObject(wrappedValue: terminalNavigation)
        self.serverWakeCoordinator = serverWakeCoordinator
        _selectedWorkspace = selectedWorkspace
        _selectedServer = selectedServer
        self.connectToServer = connectToServer
    }

    // MARK: - Filter State

    var canAddServer: Bool {
        !stateStore.workspaces.isEmpty
    }

    var selectedEnvironmentIds: Set<UUID> {
        workspaceSelectionStore.environmentFilterIDs(for: selectedWorkspace)
    }

    private var allEnvironmentIds: Set<UUID> {
        Set((selectedWorkspace?.environments ?? []).map(\.id))
    }

    var isEnvironmentFiltering: Bool {
        !selectedEnvironmentIds.isEmpty && selectedEnvironmentIds != allEnvironmentIds
    }

    func updateEnvironmentFilters(_ ids: Set<UUID>) {
        workspaceSelectionStore.updateEnvironmentFilterIDs(
            ids,
            for: selectedWorkspace
        )
    }

    private func reconcileEnvironmentFilters() {
        workspaceSelectionStore.reconcile(
            workspaces: stateStore.workspaces,
            legacyMigrationWorkspace: selectedWorkspace
        )
    }

    func setEnvironment(_ env: ServerEnvironment, selected: Bool) {
        var ids = selectedEnvironmentIds
        if selected {
            ids.insert(env.id)
        } else {
            ids.remove(env.id)
        }
        updateEnvironmentFilters(ids)
    }

    // MARK: - Computed Properties

    private var filteredServers: [Server] {
        guard let workspace = selectedWorkspace else { return [] }

        var servers = stateStore.servers.filter { $0.workspaceId == workspace.id }

        if isEnvironmentFiltering {
            let ids = selectedEnvironmentIds
            servers = servers.filter { ids.contains($0.environment.id) }
        }

        if !searchText.isEmpty {
            let lowercased = searchText.lowercased()
            servers = servers.filter {
                $0.name.lowercased().contains(lowercased) ||
                $0.host.lowercased().contains(lowercased)
            }
        }

        return servers.sorted { $0.name < $1.name }
    }

    // MARK: - Body

    var body: some View {
        let servers = filteredServers
        VStack(spacing: 0) {
            sidebarCompactHeader

            ServerLocalStorageNotice(serverManager: serverManager)

            // Server list
            if servers.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        SessionListSection(
                            servers: servers,
                            tabManager: tabManager,
                            fileTabs: fileTabs,
                            fileBrowser: fileBrowser,
                            statsTabs: statsTabs,
                            statsRuntimeStore: statsRuntimeStore,
                            selectedServerID: selectedServer?.id,
                            onConnect: { server in
                                if isServerLocked(server) {
                                    lockedServerAlert = server
                                } else {
                                    connectToServer(server)
                                }
                            },
                            unlockedServerIDs: storeManager.allowsProFeatures ? nil : stateStore.unlockedServerIDs(hasProAccess: false),
                            serverMenu: { serverRow($0).managementActions(showsConnect: false) },
                            onOpen: { selectedServer = $0 }
                        )
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 2)
                }
            }

            VStack(spacing: 8) {
                if !storeManager.allowsProFeatures && !upgradeBannerDismissed {
                    supportBanner
                        .padding(.horizontal, 16)
                }
                footerButtons
                    .padding(.horizontal, 12)
            }
            .padding(.bottom, 10)
            .padding(.top, 4)
        }
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $showingCreateWorkspace, onDismiss: finishWorkspaceCreation) {
            WorkspaceFormSheet(serverManager: serverManager) { workspace in
                selectedWorkspace = workspace
            }
            .adaptiveSoftScrollEdges()
        }
        .sheet(item: $localDiscoveryPresentation, onDismiss: resumeDiscoveredServerCreation) { presentation in
            LocalDeviceDiscoverySheet(manager: presentation.manager) { discoveredHost in
                queuedDiscoveryPrefill = ServerFormPrefill(
                    name: discoveredHost.displayName,
                    host: discoveredHost.host,
                    port: discoveredHost.port
                )
            }
            .adaptiveSoftScrollEdges()
        }
        .sheet(item: $serverFormIntent) { intent in
            ServerFormSheet(
                serverManager: serverManager,
                workspace: workspace(for: intent),
                intent: intent,
                dependencies: serverFormDependencies,
                makeLocalDiscoveryManager: makeLocalDiscoveryManager,
                onSave: { savedServer in
                    if let editedServer = intent.editedServer {
                        handleSavedServer(savedServer, originalServer: editedServer)
                    }
                    serverFormIntent = nil
                }
            )
            .adaptiveSoftScrollEdges()
            .frame(
                minWidth: 640,
                idealWidth: 700,
                maxWidth: 760,
                minHeight: 520,
                idealHeight: 620,
                maxHeight: 680
            )
        }
        .sheet(item: $serverToMove) { server in
            MoveServerSheet(
                serverManager: serverManager,
                server: server,
                onMove: { updatedServer in
                    handleSavedServer(updatedServer, originalServer: server)
                    serverToMove = nil
                }
            )
            .adaptiveSoftScrollEdges()
            .frame(
                minWidth: 520,
                idealWidth: 560,
                maxWidth: 620,
                minHeight: 360,
                idealHeight: 420,
                maxHeight: 520
            )
        }
        .proUpgradePresentation(isPresented: $showingProUpgrade, source: .sidebarBanner)
        .sheet(isPresented: $showingCreateEnvironment) {
            if let workspace = selectedWorkspace {
                EnvironmentFormSheet(
                    serverManager: serverManager,
                    workspace: workspace,
                    onSave: { updatedWorkspace, _ in
                        selectedWorkspace = updatedWorkspace
                        showingCreateEnvironment = false
                    }
                )
                .adaptiveSoftScrollEdges()
            }
        }
        .sheet(item: $editingEnvironment) { environment in
            if let workspace = selectedWorkspace {
                EnvironmentFormSheet(
                    serverManager: serverManager,
                    workspace: workspace,
                    environment: environment,
                    onSave: { updatedWorkspace, _ in
                        selectedWorkspace = updatedWorkspace
                        editingEnvironment = nil
                    }
                )
                .adaptiveSoftScrollEdges()
            }
        }
        .alert(String(localized: "Delete Environment?"), isPresented: Binding(
            get: { environmentToDelete != nil },
            set: { if !$0 { environmentToDelete = nil } }
        )) {
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) {
                guard let environment = environmentToDelete,
                      let workspace = selectedWorkspace else {
                    environmentToDelete = nil
                    return
                }
                Task {
                    defer { environmentToDelete = nil }
                    do {
                        let result = try await serverManager.deleteEnvironment(
                            environment,
                            in: workspace,
                            fallback: .production
                        )
                        selectedWorkspace = result.workspace
                        selectedServer = WorkspaceSelectionPolicy.server(
                            current: selectedServer,
                            available: serverManager.servers
                        )
                    } catch {
                        environmentDeletionError = error.localizedDescription
                    }
                }
            }
        } message: {
            let name = environmentToDelete?.displayName ?? String(localized: "Custom")
            Text(String(format: String(localized: "Servers in '%@' will be moved to Production."), name))
        }
        .alert(String(localized: "Environment Not Deleted"), isPresented: Binding(
            get: { environmentDeletionError != nil },
            set: { if !$0 { environmentDeletionError = nil } }
        )) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(environmentDeletionError ?? "")
        }
        .proFeatureAlert(
            title: String(localized: "Custom Environments"),
            message: String(localized: "Upgrade to Pro for custom environments"),
            source: .customEnvironment,
            isPresented: $showingCustomEnvironmentAlert
        )
        .onChange(of: selectedWorkspace?.id) { _ in
            reconcileEnvironmentFilters()
        }
        .onChange(of: stateStore.workspaces) { _ in
            reconcileEnvironmentFilters()
        }
        .onAppear {
            reconcileEnvironmentFilters()
        }
        .focusedValue(\.openLocalSSHDiscovery, {
            presentLocalDiscovery()
        })
        // The sidebar is hosted in its own NSHostingController, so the
        // focusedValue above can't reach the scene Commands. Register the action
        // on the shell command bridge too; ContentView republishes it.
        .onAppear {
            commandBridge.setLocalDiscovery(presentLocalDiscovery)
        }
        .onDisappear {
            commandBridge.setLocalDiscovery(nil)
        }
        .lockedItemAlert(
            .server,
            itemName: lockedServerAlert?.name ?? "",
            isPresented: Binding(
                get: { lockedServerAlert != nil },
                set: { if !$0 { lockedServerAlert = nil } }
            )
        )
    }
}
#endif
