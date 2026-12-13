//
//  ServerListScreen+iOS.swift
//  VVTerm
//

import SwiftUI

#if os(iOS)
struct ServerListScreen: View {
    static let floatingButtonSize: CGFloat = 44
    static let floatingButtonBottomPadding: CGFloat = 8

    @ObservedObject var serverManager: ServerManager
    let tabManager: TerminalTabManager
    @ObservedObject var fileTabs: RemoteFileTabManager
    let fileBrowser: RemoteFileBrowserStore
    let statsDependencies: ServerStatsScreenDependencies
    let serverFormDependencies: ServerFormDependencies
    let serverWakeCoordinator: ServerWakeCoordinator
    let voiceModelManagers: VoiceSettingsModelManagerOwner
    let makeLocalDiscoveryManager: LocalSSHDiscoveryManagerFactory
    @Binding var selectedWorkspace: Workspace?
    @Binding var selectedEnvironment: ServerEnvironment?
    let selectedServerID: UUID?
    let isSidebar: Bool
    let onServerSelected: (Server) -> Void
    let onActiveConnectionSelected: (Server) -> Void

    @Environment(\.hasVerticalToolbar) private var hasVerticalToolbar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var storeManager: StoreManager
    @EnvironmentObject var appLockManager: AppLockManager
    @State var showingAddWorkspace = false
    @State private var showingSettings = false
    @State var showingWorkspacePicker = false
    @State var showingCreateEnvironment = false
    @State var editingEnvironment: ServerEnvironment?
    @State var environmentToDelete: ServerEnvironment?
    @State private var environmentDeletionError: String?
    @AppStorage(ServerListLayout.defaultsKey) private var layout = ServerListLayout.defaultValue
    @State private(set) var searchText = ""
    @State private var showingSearch = false
    @FocusState private var searchFocused: Bool
    @State var serverFormIntent: ServerFormIntent?
    @State var serverToMove: Server?
    @State var lockedServerAlert: Server?
    @State var showingCustomEnvironmentAlert = false

    init(
        serverManager: ServerManager,
        tabManager: TerminalTabManager,
        fileTabs: RemoteFileTabManager,
        fileBrowser: RemoteFileBrowserStore,
        statsDependencies: ServerStatsScreenDependencies,
        serverFormDependencies: ServerFormDependencies,
        serverWakeCoordinator: ServerWakeCoordinator,
        voiceModelManagers: VoiceSettingsModelManagerOwner,
        makeLocalDiscoveryManager: @escaping LocalSSHDiscoveryManagerFactory,
        selectedWorkspace: Binding<Workspace?>,
        selectedEnvironment: Binding<ServerEnvironment?>,
        selectedServerID: UUID? = nil,
        isSidebar: Bool = false,
        onServerSelected: @escaping (Server) -> Void,
        onActiveConnectionSelected: @escaping (Server) -> Void
    ) {
        self.serverManager = serverManager
        self.tabManager = tabManager
        self.fileTabs = fileTabs
        self.fileBrowser = fileBrowser
        self.statsDependencies = statsDependencies
        self.serverFormDependencies = serverFormDependencies
        self.serverWakeCoordinator = serverWakeCoordinator
        self.voiceModelManagers = voiceModelManagers
        self.makeLocalDiscoveryManager = makeLocalDiscoveryManager
        self._selectedWorkspace = selectedWorkspace
        self._selectedEnvironment = selectedEnvironment
        self.selectedServerID = selectedServerID
        self.isSidebar = isSidebar
        self.onServerSelected = onServerSelected
        self.onActiveConnectionSelected = onActiveConnectionSelected
    }

    var canAddServer: Bool {
        !serverManager.workspaces.isEmpty
    }

    var serverList: some View {
        let servers = filteredServers
        return Group {
            if layout == .grouped {
                SessionListSection(
                    servers: servers, tabManager: tabManager,
                    fileTabs: fileTabs, fileBrowser: fileBrowser, selectedServerID: selectedServerID,
                    onConnect: openServer,
                    unlockedServerIDs: storeManager.allowsProFeatures ? nil : serverManager.stateStore.unlockedServerIDs(hasProAccess: false),
                    serverMenu: { server in serverRow(server).managementActions(isLocked: isServerLocked(server), showsConnect: false) },
                    onOpen: onActiveConnectionSelected
                )
            } else {
                List {
                    if !isSidebar || !servers.isEmpty {
                        serversSection(servers)
                        SessionListSection(servers: servers, tabManager: tabManager,
                                           fileTabs: fileTabs, fileBrowser: fileBrowser, selectedServerID: selectedServerID,
                                           onOpen: onActiveConnectionSelected)
                    }
                }
            }
        }
        .accessibilityIdentifier("vvterm.serverList.list")
        .overlay(alignment: .center) {
            if servers.isEmpty {
                NoServersEmptyState(
                    onAddServer: { presentAddServer() },
                    onAddWorkspace: { showingAddWorkspace = true },
                    requiresWorkspace: serverManager.workspaces.isEmpty
                )
            }
        }
    }

    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    private var isWidePhoneSidebar: Bool { isPhone && isSidebar }

    private var usesSideToolbar: Bool { isPhone && !isSidebar && hasVerticalToolbar }

    private var floatingControlInsets: EdgeInsets {
        // Align the trailing control with the native Add button.
        let side: CGFloat = isSidebar ? (isPhone ? 22 : 10) : 20
        let bottom: CGFloat = isSidebar ? (isPhone ? 26 : 12) : Self.floatingButtonBottomPadding
        return EdgeInsets(top: 0, leading: side, bottom: bottom, trailing: side)
    }

    private var navigationContent: some View {
        Group {
            if isSidebar {
                serverList
                    .scrollContentBackground(.hidden)
            } else {
                serverList
                    .navigationTitle("Servers")
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .listStyle(.sidebar)
        .background {
            if !isSidebar && layout == .grouped {
                Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
            }
        }
        .toolbar {
            if usesSideToolbar {
                ToolbarItemGroup(placement: .bottomBar) {
                    Button { showingSearch = true } label: {
                        Label("Search servers", systemImage: "magnifyingglass")
                    }
                    .accessibilityIdentifier("vvterm.serverList.search")
                    if selectedWorkspace != nil {
                        environmentFilterMenu
                    }
                }
            }
            ToolbarItem(placement: .principal) {
                workspaceToolbarButton.accessibilityIdentifier("vvterm.sidebar.workspace")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { presentAddServer() } label: { Label("Add Server", systemImage: "plus") }
                    .accessibilityIdentifier("vvterm.serverList.add")
            }
            ToolbarItem(placement: .navigationBarLeading) {
                Button { showingSettings = true } label: { Label("Settings", systemImage: "gear") }
                    .accessibilityIdentifier("vvterm.serverList.settings")
            }
        }
    }

    private var searchControl: some View {
        HStack(spacing: 0) {
            Image(systemName: "magnifyingglass")
                .frame(width: Self.floatingButtonSize, height: Self.floatingButtonSize)
                .accessibilityHidden(true)
                .overlay {
                    if !showingSearch {
                        Button { showingSearch = true } label: {
                            Color.clear.contentShape(Rectangle())
                        }
                        .accessibilityLabel(Text("Search servers"))
                        .accessibilityIdentifier("vvterm.serverList.search")
                    }
                }
            if showingSearch {
                TextField("Search servers", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .onAppear { searchFocused = true }
                    .accessibilityIdentifier("vvterm.serverList.searchField")
                Button {
                    searchFocused = false
                    searchText = ""
                    showingSearch = false
                } label: {
                    Label("Close", systemImage: "xmark.circle.fill")
                        .frame(minWidth: Self.floatingButtonSize, minHeight: Self.floatingButtonSize)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("vvterm.serverList.closeSearch")
            }
        }
        .background { Color.clear.adaptiveGlass().allowsHitTesting(false).accessibilityHidden(true) }
    }

    var body: some View {
        navigationContent
        .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
            let floatsSearch = !usesSideToolbar || showingSearch
            let floatsFilter = selectedWorkspace != nil && !usesSideToolbar
            if floatsSearch || floatsFilter {
                HStack(spacing: 8) {
                    if floatsSearch { searchControl }
                    if floatsFilter {
                        environmentFilterMenu
                            .adaptiveGlassCircle()
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .animation(showingSearch && !reduceMotion ? .easeInOut(duration: 0.25) : nil, value: showingSearch)
                .padding(floatingControlInsets)
            }
        }
        .ignoresSafeArea(.container, edges: isWidePhoneSidebar ? .bottom : [])
        .sheet(isPresented: $showingAddWorkspace) {
            NavigationStack {
                WorkspaceFormSheet(
                    serverManager: serverManager,
                    onSave: { workspace in
                        selectedWorkspace = workspace
                        showingAddWorkspace = false
                    }
                )
            }
            .adaptiveSoftScrollEdges()
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView(
                statsPreferencesStore: statsDependencies.preferencesStore,
                voiceModelManagers: voiceModelManagers,
                remoteSessionBackends: tabManager.remoteSessionCoordinator.backendMetadata
            )
                .modifier(AppearanceModifier())
                .adaptiveSoftScrollEdges()
        }
        .sheet(isPresented: $showingWorkspacePicker) {
            NavigationStack {
                WorkspacePickerSheet(
                    serverManager: serverManager,
                    selectedWorkspace: $selectedWorkspace,
                    onDismiss: { showingWorkspacePicker = false }
                )
            }
            .adaptiveSoftScrollEdges()
        }
        .sheet(item: $serverFormIntent) { intent in
            NavigationStack {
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
            }
            .adaptiveSoftScrollEdges()
        }
        .sheet(item: $serverToMove) { server in
            NavigationStack {
                MoveServerSheet(
                    serverManager: serverManager,
                    server: server,
                    onMove: { updatedServer in
                        handleSavedServer(updatedServer, originalServer: server)
                        serverToMove = nil
                    }
                )
            }
            .adaptiveSoftScrollEdges()
        }
        .sheet(isPresented: $showingCreateEnvironment) {
            if let workspace = selectedWorkspace {
                EnvironmentFormSheet(
                    serverManager: serverManager,
                    workspace: workspace,
                    onSave: { updatedWorkspace, newEnvironment in
                        selectedWorkspace = updatedWorkspace
                        selectedEnvironment = newEnvironment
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
                    onSave: { updatedWorkspace, updatedEnvironment in
                        selectedWorkspace = updatedWorkspace
                        if selectedEnvironment?.id == updatedEnvironment.id {
                            selectedEnvironment = updatedEnvironment
                        }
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
                        selectedEnvironment = WorkspaceSelectionPolicy.environment(
                            current: selectedEnvironment,
                            afterDeleting: environment.id,
                            result: result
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
        .lockedItemAlert(
            .server,
            itemName: lockedServerAlert?.name ?? "",
            isPresented: Binding(
                get: { lockedServerAlert != nil },
                set: { if !$0 { lockedServerAlert = nil } }
            )
        )
        .proFeatureAlert(
            title: String(localized: "Custom Environments"),
            message: String(localized: "Upgrade to Pro for custom environments"),
            source: .customEnvironment,
            isPresented: $showingCustomEnvironmentAlert
        )
    }
}
#endif
