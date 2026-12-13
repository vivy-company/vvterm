#if os(macOS)
import SwiftUI

extension ServerSidebarView {
    func presentLocalDiscovery() {
        guard localDiscoveryPresentation == nil else { return }
        localDiscoveryPresentation = LocalDeviceDiscoveryPresentation(
            makeManager: makeLocalDiscoveryManager
        )
    }

    func resumeDiscoveredServerCreation() {
        guard let queued = queuedDiscoveryPrefill else { return }
        presentAddServer(prefill: queued)
    }

    // MARK: - Compact Top Bar

    var sidebarCompactHeader: some View {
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

    var filterControl: some View {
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

    var environments: [ServerEnvironment] {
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

    func isServerLocked(_ server: Server) -> Bool {
        stateStore.isServerLocked(server, hasProAccess: storeManager.allowsProFeatures)
    }

    func serverRow(_ server: Server) -> ServerRow {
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
            onConnect: connectToServer,
            onLockedTap: { lockedServerAlert = server }
        )
    }

    private func selectServer(_ server: Server) {
        Task { @MainActor in
            guard await appLockManager.ensureServerUnlocked(server) else { return }
            selectedServer = server
        }
    }

    private func startWake(for server: Server) {
        Task {
            guard await appLockManager.ensureServerUnlocked(server) else { return }
            serverWakeCoordinator.start(for: server)
        }
    }

    func handleSavedServer(_ server: Server, originalServer: Server) {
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
}
#endif
