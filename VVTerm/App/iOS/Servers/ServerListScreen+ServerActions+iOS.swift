import SwiftUI
#if os(iOS)

extension ServerListScreen {
    func handleSavedServer(_ server: Server, originalServer: Server) {
        let movedAcrossWorkspaces = originalServer.workspaceId != server.workspaceId

        if movedAcrossWorkspaces,
           let destinationWorkspace = serverManager.workspace(withId: server.workspaceId) {
            selectedWorkspace = destinationWorkspace
            selectedEnvironment = nil
            return
        }

        if let selectedEnvironment,
           selectedEnvironment.id != server.environment.id {
            self.selectedEnvironment = nil
        }
    }

    private var environmentOptions: [ServerEnvironment] {
        selectedWorkspace?.environments ?? ServerEnvironment.builtInEnvironments
    }

    private var selectedWorkspaceName: String {
        selectedWorkspace?.name ?? String(localized: "Select Workspace")
    }

    private var selectedWorkspaceColorHex: String {
        selectedWorkspace?.colorHex ?? "#007AFF"
    }

    private var filteredServerCountText: String {
        let serverCount = filteredServers.count
        if serverCount == 1 {
            return LocalizedFormat.string("%lld server", Int64(serverCount))
        }
        return LocalizedFormat.string("%lld servers", Int64(serverCount))
    }

    var workspaceToolbarButton: some View {
        Button {
            showingWorkspacePicker = true
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color.fromHex(selectedWorkspaceColorHex))
                    .frame(width: 8, height: 8)

                Text(selectedWorkspaceName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 220, alignment: .center)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(selectedWorkspaceName)
        .accessibilityValue(filteredServerCountText)
        .accessibilityHint(String(localized: "Opens the workspace picker"))
    }

    @ViewBuilder
    func serversSection(_ servers: [Server]) -> some View {
        Section {
            if servers.isEmpty {
                Color.clear
                    .frame(height: 1)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                ForEach(servers) { server in
                    serverRow(server)
                    .accessibilityIdentifier(
                        "vvterm.serverList.server.\(server.id.uuidString)"
                    )
                }
            }
        } header: {
            Text("Servers")
        }
    }

    func isServerLocked(_ server: Server) -> Bool {
        serverManager.isServerLocked(server, hasProAccess: storeManager.allowsProFeatures)
    }

    func openServer(_ server: Server) {
        if isServerLocked(server) {
            lockedServerAlert = server
        } else {
            onServerSelected(server)
        }
    }

    func serverRow(_ server: Server) -> ServerListRow {
        ServerListRow(
            serverManager: serverManager,
            server: server,
            isSidebar: isSidebar,
            onTap: { onServerSelected(server) },
            onEdit: { serverFormIntent = .edit(server) },
            onMove: { serverToMove = server },
            onDuplicate: { serverFormIntent = .duplicate(server) },
            onWake: { startWake(for: server) },
            onLockedTap: { lockedServerAlert = server }
        )
    }

    var environmentFilterMenu: some View {
        EnvironmentFilterMenu(
            selected: $selectedEnvironment,
            environments: environmentOptions,
            serverCounts: serverCountsByEnvironment,
            onCreateCustom: {
                if storeManager.allowsProFeatures {
                    showingCreateEnvironment = true
                } else {
                    showingCustomEnvironmentAlert = true
                }
            },
            onEditCustom: { environment in
                if storeManager.allowsProFeatures {
                    editingEnvironment = environment
                } else {
                    showingCustomEnvironmentAlert = true
                }
            },
            onDeleteCustom: { environment in
                if storeManager.allowsProFeatures {
                    environmentToDelete = environment
                } else {
                    showingCustomEnvironmentAlert = true
                }
            }
        )
    }

    var filteredServers: [Server] {
        var servers = selectedWorkspace.map { serverManager.servers(in: $0, environment: selectedEnvironment) }
            ?? serverManager.servers

        if !searchText.isEmpty {
            let lowercased = searchText.lowercased()
            servers = servers.filter {
                $0.name.lowercased().contains(lowercased) ||
                $0.host.lowercased().contains(lowercased)
            }
        }

        return selectedWorkspace == nil ? servers : servers.sorted { $0.name < $1.name }
    }

    private var serverCountsByEnvironment: [UUID: Int] {
        guard let workspace = selectedWorkspace else { return [:] }

        var counts: [UUID: Int] = [:]
        let workspaceServers = serverManager.servers.filter { $0.workspaceId == workspace.id }

        for env in workspace.environments {
            counts[env.id] = workspaceServers.filter { $0.environment.id == env.id }.count
        }

        return counts
    }

    func presentAddServer() {
        switch ServerCreationPresentationPolicy.initialStep(canAddServer: canAddServer) {
        case .createWorkspace:
            showingAddWorkspace = true
        case .createServer:
            serverFormIntent = .create(prefill: nil)
        }
    }

    func workspace(for intent: ServerFormIntent) -> Workspace? {
        guard let sourceServer = intent.sourceServer else { return selectedWorkspace }
        return serverManager.workspaces.first { $0.id == sourceServer.workspaceId }
    }

    private func startWake(for server: Server) {
        Task {
            guard await appLockManager.ensureServerUnlocked(server) else { return }
            serverWakeCoordinator.start(for: server)
        }
    }

    func server(for serverId: UUID) -> Server? {
        serverManager.servers.first { $0.id == serverId }
    }
}

#endif
