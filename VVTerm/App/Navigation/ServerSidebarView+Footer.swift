#if os(macOS)
import SwiftUI

extension ServerSidebarView {
    @ViewBuilder
    var emptyState: some View {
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

    var supportBanner: some View {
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

    var footerButtons: some View {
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

    func presentAddServer(prefill: ServerFormPrefill? = nil) {
        switch ServerCreationPresentationPolicy.initialStep(canAddServer: canAddServer) {
        case .createWorkspace:
            queuedDiscoveryPrefill = prefill
            showingCreateWorkspace = true
        case .createServer:
            queuedDiscoveryPrefill = nil
            serverFormIntent = .create(prefill: prefill)
        }
    }

    func workspace(for intent: ServerFormIntent) -> Workspace? {
        guard let sourceServer = intent.sourceServer else { return selectedWorkspace }
        return stateStore.workspace(withID: sourceServer.workspaceId)
    }

    func finishWorkspaceCreation() {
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
