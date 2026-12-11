#if os(macOS)
import SwiftUI

// MARK: - Server Sidebar View (macOS)

struct ServerSidebarView: View {
    let serverManager: ServerManager
    let serverFormDependencies: ServerFormDependencies
    let makeLocalDiscoveryManager: LocalSSHDiscoveryManagerFactory
    @ObservedObject private var stateStore: ServerStateStore
    @ObservedObject private var workspaceSelectionStore: WorkspaceSelectionStore
    @Binding var selectedWorkspace: Workspace?
    @Binding var selectedServer: Server?

    @EnvironmentObject private var storeManager: StoreManager
    @EnvironmentObject private var appLockManager: AppLockManager
    @EnvironmentObject private var viewTabConfig: ViewTabConfigurationManager
    private let fileTabs: RemoteFileTabManager
    private let fileBrowser: RemoteFileBrowserStore
    private let statsTabs: StatsTabManager
    private let statsRuntimeStore: ServerStatsRuntimeStore
    private let tabManager: TerminalTabManager
    @ObservedObject private var terminalNavigation: TerminalSessionNavigationProjection
    private let serverWakeCoordinator: ServerWakeCoordinator
    @EnvironmentObject private var commandBridge: MacShellCommandBridge
    @EnvironmentObject private var windowChrome: MacWindowChromeState

    @State private var showingCreateWorkspace = false
    @State private var localDiscoveryPresentation: LocalDeviceDiscoveryPresentation?
    @State private var showingProUpgrade = false
    @AppStorage("sidebarUpgradeBannerDismissed") private var upgradeBannerDismissed = false
    @State private var showingEnvironmentFilters = false
    @State private var showingCreateEnvironment = false
    @State private var showingCustomEnvironmentAlert = false
    @State private var editingEnvironment: ServerEnvironment?
    @State private var environmentToDelete: ServerEnvironment?
    @State private var environmentDeletionError: String?
    @State private var searchText = ""
    @State private var serverFormIntent: ServerFormIntent?
    @State private var serverToMove: Server?
    @State private var lockedServerAlert: Server?
    @State private var queuedDiscoveryPrefill: ServerFormPrefill?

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
        selectedServer: Binding<Server?>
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
    }

    // MARK: - Filter State

    private var canAddServer: Bool {
        !stateStore.workspaces.isEmpty
    }

    private var selectedEnvironmentIds: Set<UUID> {
        workspaceSelectionStore.environmentFilterIDs(for: selectedWorkspace)
    }

    private var allEnvironmentIds: Set<UUID> {
        Set((selectedWorkspace?.environments ?? []).map(\.id))
    }

    private var isEnvironmentFiltering: Bool {
        !selectedEnvironmentIds.isEmpty && selectedEnvironmentIds != allEnvironmentIds
    }

    private func updateEnvironmentFilters(_ ids: Set<UUID>) {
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

    private func setEnvironment(_ env: ServerEnvironment, selected: Bool) {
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

    private func presentLocalDiscovery() {
        guard localDiscoveryPresentation == nil else { return }
        localDiscoveryPresentation = LocalDeviceDiscoveryPresentation(
            makeManager: makeLocalDiscoveryManager
        )
    }

    private func resumeDiscoveredServerCreation() {
        guard let queued = queuedDiscoveryPrefill else { return }
        presentAddServer(prefill: queued)
    }

    // MARK: - Compact Top Bar

    private var sidebarCompactHeader: some View {
        HStack(spacing: 0) {
            MacWindowDragArea()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.leading, windowChrome.metrics.collapsedDetailLeadingInset)
        .padding(.trailing, 8)
        .frame(height: windowChrome.metrics.headerHeight)
    }

    // MARK: - Sidebar Filter

    private var filterSymbol: String {
        isEnvironmentFiltering || !searchText.isEmpty ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
    }

    private var filterControl: some View {
        Button { showingEnvironmentFilters.toggle() } label: {
            Label("Filter", systemImage: filterSymbol)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .modifier(SidebarControlHover(isPresented: showingEnvironmentFilters))
        }
        .help("Filter")
        .accessibilityIdentifier("vvterm.sidebar.environments")
        .popover(isPresented: $showingEnvironmentFilters, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search servers", text: $searchText)
                        .textFieldStyle(.plain)
                        .onSubmit { showingEnvironmentFilters = false }
                        .onExitCommand {
                            searchText = ""
                            showingEnvironmentFilters = false
                        }
                        .accessibilityIdentifier("vvterm.sidebar.filterField")
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Label("Clear", systemImage: "xmark.circle.fill")
                                .labelStyle(.iconOnly)
                        }
                        .help("Clear")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                Divider()
                ViewThatFits(in: .vertical) {
                    environmentChoices
                    ScrollView { environmentChoices }.frame(height: 300)
                }
                .frame(maxHeight: 300)
                .padding(.horizontal, 8)
                Divider()
                addEnvironmentButton
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
            }
            .frame(width: 224)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var environments: [ServerEnvironment] {
        selectedWorkspace?.environments ?? ServerEnvironment.builtInEnvironments
    }

    private var environmentChoices: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                updateEnvironmentFilters([])
            } label: {
                HStack {
                    Label("All Environments", systemImage: "square.3.layers.3d")
                    Spacer()
                    if !isEnvironmentFiltering { Image(systemName: "checkmark") }
                }
                .contentShape(Rectangle())
            }
            .labelStyle(.titleAndIcon)
            .accessibilityAddTraits(isEnvironmentFiltering ? [] : .isSelected)
            .padding(8)
            SidebarPopoverDivider()
            ForEach(environments) { environment in
                let selected = selectedEnvironmentIds.contains(environment.id)
                Button {
                    setEnvironment(environment, selected: !selected)
                } label: {
                    HStack {
                        Circle().fill(environment.color).frame(width: 9, height: 9)
                        Text(environment.displayName).lineLimit(1)
                        Spacer()
                        Image(systemName: selected ? "checkmark.square.fill" : "square")
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .padding(8)
                .contextMenu {
                    if !environment.isBuiltIn {
                        Button("Edit Environment") {
                            showingEnvironmentFilters = false
                            if storeManager.allowsProFeatures { editingEnvironment = environment }
                            else { showingCustomEnvironmentAlert = true }
                        }
                        Button("Delete Environment", role: .destructive) {
                            showingEnvironmentFilters = false
                            if storeManager.allowsProFeatures { environmentToDelete = environment }
                            else { showingCustomEnvironmentAlert = true }
                        }
                    }
                }
            }
        }
        .padding(.vertical, 5)
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    private var addEnvironmentButton: some View {
        Button {
            showingEnvironmentFilters = false
            if storeManager.allowsProFeatures { showingCreateEnvironment = true }
            else { showingCustomEnvironmentAlert = true }
        } label: {
            Label("New Environment", systemImage: "plus")
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .disabled(selectedWorkspace == nil)
    }

    // MARK: - Empty States

    private func isServerLocked(_ server: Server) -> Bool {
        stateStore.isServerLocked(server, hasProAccess: storeManager.allowsProFeatures)
    }

    private func serverRow(_ server: Server) -> ServerRow {
        ServerRow(
            serverManager: serverManager,
            terminalNavigation: terminalNavigation,
            server: server,
            isSelected: selectedServer?.id == server.id,
            isLocked: isServerLocked(server),
            onSelect: { selectServer(server) },
            onEdit: { serverFormIntent = .edit($0) },
            onMove: { serverToMove = $0 },
            onDuplicate: { serverFormIntent = .duplicate($0) },
            onWake: { startWake(for: $0) },
            onConnect: { connectToServer($0) },
            onLockedTap: { lockedServerAlert = server }
        )
    }

    private func selectServer(_ server: Server) {
        Task { @MainActor in
            guard await appLockManager.ensureServerUnlocked(server) else { return }
            selectedServer = server
        }
    }

    private func connectToServer(_ server: Server) {
        Task {
            guard await appLockManager.ensureServerUnlocked(server) else { return }
            let defaultView = viewTabConfig.configuration.defaultTab
            switch defaultView {
            case .terminal:
                do {
                    let tab = try await tabManager.openTab(for: server)
                    await MainActor.run {
                        selectedServer = server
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
                    selectedServer = server
                    tabManager.sessionState.selectView(.files, for: server.id)
                    fileTabs.selectTab(fileTab)
                }
            case .stats:
                await MainActor.run {
                    _ = statsTabs.openTab(for: server.id)
                    selectedServer = server
                    tabManager.sessionState.selectView(.stats, for: server.id)
                }
            }
        }
    }

    private func startWake(for server: Server) {
        Task {
            guard await appLockManager.ensureServerUnlocked(server) else { return }
            serverWakeCoordinator.start(for: server)
        }
    }

    private func handleSavedServer(_ server: Server, originalServer: Server) {
        let movedAcrossWorkspaces = originalServer.workspaceId != server.workspaceId

        if movedAcrossWorkspaces,
           let destinationWorkspace = stateStore.workspace(withID: server.workspaceId) {
            selectedWorkspace = destinationWorkspace
            selectedServer = server
            return
        }

        if isEnvironmentFiltering && !selectedEnvironmentIds.contains(server.environment.id) {
            updateEnvironmentFilters([])
        }

        if selectedServer?.id == server.id {
            selectedServer = server
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            if isEnvironmentFiltering {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 32))
                    .foregroundStyle(.tertiary)
                Text("No servers match the current filters.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button {
                    updateEnvironmentFilters([])
                } label: {
                    Text("Clear Filters")
                }
                .buttonStyle(.bordered)
            } else if !searchText.isEmpty {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 32))
                    .foregroundStyle(.tertiary)
                Text("No servers found.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if stateStore.workspaces.isEmpty {
                Image(systemName: "folder")
                    .font(.system(size: 32))
                    .foregroundStyle(.tertiary)
                Text("No workspaces available.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button {
                    showingCreateWorkspace = true
                } label: {
                    Text("Create Workspace")
                }
                .buttonStyle(.bordered)
            } else {
                Image(systemName: "server.rack")
                    .font(.system(size: 32))
                    .foregroundStyle(.tertiary)
                Text("No servers in this workspace.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button {
                    presentAddServer()
                } label: {
                    Text("Add Server")
                }
                .buttonStyle(.bordered)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Support Banner

    private var supportBanner: some View {
        HStack(spacing: 0) {
            Button { showingProUpgrade = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.body)
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Support VVTerm")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Upgrade to Pro")
                            .font(.subheadline)
                            .foregroundStyle(.primary.opacity(0.82))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            SidebarCloseButton(title: "Dismiss", size: 28) {
                upgradeBannerDismissed = true
            }
            .accessibilityIdentifier("vvterm.sidebar.dismissUpgrade")
        }
        .buttonStyle(.plain)
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .background(
            LinearGradient(colors: [.orange.opacity(0.32), .yellow.opacity(0.18)],
                           startPoint: .leading, endPoint: .trailing),
            in: Capsule()
        )
    }

    // MARK: - Footer Buttons

    private var footerButtons: some View {
        HStack(spacing: 4) {
            WorkspacePicker(
                serverManager: serverManager,
                selectedWorkspace: $selectedWorkspace,
                onCreate: { showingCreateWorkspace = true }
            )
            Spacer(minLength: 0)
            filterControl

            Button { presentAddServer() } label: {
                Label("Add Server", systemImage: "externaldrive.badge.plus")
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                    .modifier(SidebarControlHover())
            }
            .disabled(!canAddServer)
            .help("Add Server")
            .accessibilityIdentifier("vvterm.sidebar.addServer")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(.primary.opacity(0.82))
    }

    private func presentAddServer(prefill: ServerFormPrefill? = nil) {
        switch ServerCreationPresentationPolicy.initialStep(canAddServer: canAddServer) {
        case .createWorkspace:
            queuedDiscoveryPrefill = prefill
            showingCreateWorkspace = true
        case .createServer:
            queuedDiscoveryPrefill = nil
            serverFormIntent = .create(prefill: prefill)
        }
    }

    private func workspace(for intent: ServerFormIntent) -> Workspace? {
        guard let sourceServer = intent.sourceServer else { return selectedWorkspace }
        return stateStore.workspace(withID: sourceServer.workspaceId)
    }

    private func finishWorkspaceCreation() {
        defer { queuedDiscoveryPrefill = nil }
        guard ServerCreationPresentationPolicy.shouldResumePrefilledServer(
            hasPrefill: queuedDiscoveryPrefill != nil,
            canAddServer: canAddServer,
            isPresentingServer: serverFormIntent != nil
        ) else { return }
        presentAddServer(prefill: queuedDiscoveryPrefill)
    }
}
#endif
