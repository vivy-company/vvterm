#if os(macOS)
import SwiftUI

struct WorkspacePicker: View {
    @EnvironmentObject private var storeManager: StoreManager
    let serverManager: ServerManager
    @ObservedObject private var stateStore: ServerStateStore
    @Binding var selectedWorkspace: Workspace?
    let onCreate: () -> Void

    @State private var isPresented = false
    @State private var destination: Destination?
    @State private var workspaceToDelete: Workspace?
    @State private var deletionError: String?
    @State private var lockedWorkspaceAlert: Workspace?

    private enum Destination: Hashable, Identifiable {
        case edit(Workspace)
        case manageServers(Workspace)

        var id: Self { self }
    }

    init(serverManager: ServerManager, selectedWorkspace: Binding<Workspace?>, onCreate: @escaping () -> Void) {
        self.serverManager = serverManager
        _stateStore = ObservedObject(wrappedValue: serverManager.stateStore)
        _selectedWorkspace = selectedWorkspace
        self.onCreate = onCreate
    }

    var body: some View {
        let name = selectedWorkspace.map { Text(verbatim: $0.name) } ?? Text("Select Workspace")
        Button { isPresented.toggle() } label: {
            HStack(spacing: 5) {
                if let workspace = selectedWorkspace {
                    Circle().fill(Color.fromHex(workspace.colorHex)).frame(width: 8, height: 8)
                } else {
                    Image(systemName: "folder")
                }
                name.font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 28)
            .contentShape(Capsule())
            .modifier(SidebarControlHover(isPresented: isPresented))
        }
        .accessibilityLabel(Text("Select Workspace"))
        .accessibilityValue(name)
        .accessibilityIdentifier("vvterm.sidebar.workspace")
        .help(name)
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            choices
        }
        .sheet(item: $destination) { destination in
            switch destination {
            case .edit(let workspace):
                WorkspaceFormSheet(serverManager: serverManager, workspace: workspace) { updated in
                    if selectedWorkspace?.id == updated.id { selectedWorkspace = updated }
                }
                .adaptiveSoftScrollEdges()
            case .manageServers(let workspace):
                LockedWorkspaceServerManagementSheet(serverManager: serverManager, workspace: workspace)
                    .adaptiveSoftScrollEdges()
                    .frame(width: 560, height: 460)
            }
        }
        .lockedItemAlert(
            .workspace,
            itemName: lockedWorkspaceAlert?.name ?? "",
            isPresented: Binding(
                get: { lockedWorkspaceAlert != nil },
                set: { if !$0 { lockedWorkspaceAlert = nil } }
            )
        )
        .alert("Delete Workspace?", isPresented: Binding(
            get: { workspaceToDelete != nil },
            set: { if !$0 { workspaceToDelete = nil } }
        )) {
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) {
                guard let workspace = workspaceToDelete else { return }
                Task {
                    do {
                        try await serverManager.deleteWorkspace(workspace)
                    } catch {
                        deletionError = error.localizedDescription
                    }
                }
            }
        } message: {
            Text(deleteWarningText(for: workspaceToDelete))
        }
        .alert("Error", isPresented: Binding(
            get: { deletionError != nil },
            set: { if !$0 { deletionError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deletionError ?? "")
        }
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !stateStore.workspaces.isEmpty {
                ViewThatFits(in: .vertical) {
                    rows
                    ScrollView { rows }.frame(height: 300)
                }
                .frame(maxHeight: 300)
                SidebarPopoverDivider()
                    .padding(.vertical, 4)
            }
            Button {
                isPresented = false
                onCreate()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus").frame(width: 16)
                    Text("New Workspace")
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .contentShape(Rectangle())
                .workspaceRowHover()
            }
        }
        .padding(8)
        .frame(width: 272)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.primary)
        .labelStyle(.titleAndIcon)
        .buttonStyle(.plain)
    }

    private var rows: some View {
        VStack(spacing: 2) {
            ForEach(stateStore.workspaces) { workspace in
                WorkspaceSwitcherRow(
                    workspace: workspace,
                    isSelected: selectedWorkspace?.id == workspace.id,
                    isLocked: stateStore.isWorkspaceLocked(workspace, hasProAccess: storeManager.allowsProFeatures),
                    serverCount: serverCount(for: workspace),
                    onSelect: {
                        selectedWorkspace = workspace
                        isPresented = false
                    },
                    onEdit: {
                        isPresented = false
                        destination = .edit(workspace)
                    },
                    onLockedTap: {
                        isPresented = false
                        lockedWorkspaceAlert = workspace
                    },
                    onManageServers: {
                        isPresented = false
                        destination = .manageServers(workspace)
                    },
                    onDeleteRequest: {
                        isPresented = false
                        workspaceToDelete = workspace
                    }
                )
            }
        }
    }

    private func serverCount(for workspace: Workspace) -> Int {
        stateStore.servers(in: workspace, environment: nil).count
    }

    private func deleteWarningText(for workspace: Workspace?) -> String {
        guard let workspace else {
            return String(localized: "This will delete the workspace and all servers in it. This cannot be undone.")
        }
        let count = serverCount(for: workspace)
        if count == 0 {
            return String(localized: "This will delete the workspace. This cannot be undone.")
        }
        if count == 1 {
            return String(localized: "This will delete the workspace and its 1 server. This cannot be undone.")
        }
        return String(
            format: String(localized: "This will delete the workspace and all %lld servers in it. This cannot be undone."),
            Int64(count)
        )
    }
}

private extension View {
    @ViewBuilder
    func workspaceRowHover() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            modifier(SidebarControlHover(in: ConcentricRectangle(corners: .concentric(minimum: .fixed(10)))))
        } else {
            modifier(SidebarControlHover(in: RoundedRectangle(cornerRadius: 10)))
        }
        #else
        modifier(SidebarControlHover(in: RoundedRectangle(cornerRadius: 10)))
        #endif
    }
}

private struct WorkspaceSwitcherRow: View {
    let workspace: Workspace
    let isSelected: Bool
    let isLocked: Bool
    let serverCount: Int
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onLockedTap: () -> Void
    let onManageServers: () -> Void
    let onDeleteRequest: () -> Void

    private var countDescription: String {
        serverCount == 1 ? String(localized: "1 server") : LocalizedFormat.string("%lld servers", Int64(serverCount))
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: isLocked ? onLockedTap : onSelect) {
                HStack(spacing: 8) {
                    ZStack {
                        if isLocked {
                            Image(systemName: "lock.fill").font(.caption)
                        } else if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.fromHex(workspace.colorHex))
                        } else {
                            Circle().fill(Color.fromHex(workspace.colorHex)).frame(width: 8, height: 8)
                        }
                    }
                    .frame(width: 16)
                    Text(workspace.name).lineLimit(1)
                    Spacer(minLength: 4)
                    Label {
                        Text(serverCount, format: .number).monospacedDigit()
                    } icon: {
                        Image(systemName: "server.rack")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .help(countDescription)
                }
                .padding(.trailing, 4)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(verbatim: workspace.name))
            .accessibilityValue(Text(verbatim: countDescription))
            .accessibilityHint(isLocked ? Text("Unlock with Pro") : Text("Switch to Workspace"))
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            ZStack {
                if !isLocked || serverCount > 0 {
                    let title: LocalizedStringKey = isLocked ? "Manage Servers" : "Edit Workspace"
                    Button(action: isLocked ? onManageServers : onEdit) {
                        Label(title, systemImage: isLocked ? "arrow.right.arrow.left" : "pencil")
                            .labelStyle(.iconOnly)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                            .modifier(SidebarControlHover())
                    }
                    .help(Text(title))
                    .accessibilityValue(Text(verbatim: workspace.name))
                }
            }
            .frame(width: 28)
        }
        .padding(.horizontal, 8)
        .foregroundStyle(isLocked ? .secondary : .primary)
        .contentShape(Rectangle())
        .workspaceRowHover()
        .contextMenu {
            if isLocked {
                Button {
                    onLockedTap()
                } label: {
                    Label("Unlock with Pro", systemImage: "lock.open.fill")
                }

                if serverCount > 0 {
                    Button {
                        onManageServers()
                    } label: {
                        Label("Manage Servers", systemImage: "server.rack")
                    }
                }
            } else {
                Button {
                    onSelect()
                } label: {
                    Label("Switch to Workspace", systemImage: "arrow.right.circle")
                }

                Divider()

                Button {
                    onEdit()
                } label: {
                    Label("Edit Workspace", systemImage: "pencil")
                }

                Button(role: .destructive) {
                    onDeleteRequest()
                } label: {
                    Label("Delete Workspace", systemImage: "trash")
                }
            }
        }
    }
}
#endif
