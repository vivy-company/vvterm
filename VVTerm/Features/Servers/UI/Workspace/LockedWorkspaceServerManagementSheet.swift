import SwiftUI

struct LockedWorkspaceServerManagementSheet: View {
    @Environment(\.dismiss) private var dismiss
    let serverManager: ServerManager
    @ObservedObject private var stateStore: ServerStateStore
    let workspace: Workspace

    @State private var serverToMove: Server?

    init(serverManager: ServerManager, workspace: Workspace) {
        self.serverManager = serverManager
        _stateStore = ObservedObject(wrappedValue: serverManager.stateStore)
        self.workspace = workspace
    }

    private var workspaceServers: [Server] {
        stateStore.servers
            .filter { $0.workspaceId == workspace.id }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        #if os(iOS)
        content
        #else
        VStack(spacing: 0) {
            DialogSheetHeader(title: "Manage Locked Workspace") {
                dismiss()
            }

            Divider()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        #endif
    }

    private var content: some View {
        Group {
            if workspaceServers.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "tray")
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                    Text("No servers left in this workspace.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
            } else {
                List {
                    Section {
                        ForEach(workspaceServers) { server in
                            HStack(spacing: 12) {
                                ServerIconView(server: server, size: 20)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.name)
                                        .fontWeight(.medium)

                                    Text(server.displayAddress)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(server.environment.color)
                                        .frame(width: 8, height: 8)
                                    Text(server.environment.displayShortName)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Button("Move") {
                                    serverToMove = server
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        Text(workspace.name)
                    } footer: {
                        Text("Move servers into an unlocked workspace to keep them accessible on the free plan.")
                    }
                }
                #if os(iOS)
                .listStyle(.insetGrouped)
                #else
                .listStyle(.inset)
                #endif
            }
        }
        #if os(iOS)
        .navigationTitle("Manage Locked Workspace")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                SheetDismissButton(title: "Done") { dismiss() }
            }
        }
        #endif
        .sheet(item: $serverToMove) { server in
            #if os(iOS)
            NavigationStack {
                MoveServerSheet(
                    serverManager: serverManager,
                    server: server,
                    onMove: { _ in
                        serverToMove = nil
                    }
                )
            }
            .adaptiveSoftScrollEdges()
            #else
            MoveServerSheet(
                serverManager: serverManager,
                server: server,
                onMove: { _ in
                    serverToMove = nil
                }
            )
            #endif
        }
        .adaptiveSoftScrollEdges()
    }
}
