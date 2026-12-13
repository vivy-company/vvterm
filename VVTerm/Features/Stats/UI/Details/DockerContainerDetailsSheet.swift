import SwiftUI

struct DockerContainerDetailsSheet: View {
    let performAction: ((DockerContainerAction, DockerContainer) async throws -> DockerStats)?
    let onDockerUpdated: (DockerStats) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var container: DockerContainer
    @State private var activeAction: DockerContainerAction?
    @State private var actionTask: Task<Void, Never>?
    @State private var errorMessage = ""
    @State private var showingError = false

    init(
        container: DockerContainer,
        performAction: ((DockerContainerAction, DockerContainer) async throws -> DockerStats)?,
        onDockerUpdated: @escaping (DockerStats) -> Void
    ) {
        self.performAction = performAction
        self.onDockerUpdated = onDockerUpdated
        _container = State(initialValue: container)
    }

    var body: some View {
        sheetContent
            .alert(String(localized: "Could Not Update Container"), isPresented: $showingError) {
                Button(String(localized: "OK"), role: .cancel) {}
            } message: {
                Text(errorMessage)
            }
            #if os(iOS)
            .presentationDetents([.medium, .large])
            #endif
            .onDisappear {
                actionTask?.cancel()
                actionTask = nil
                activeAction = nil
            }
            .adaptiveSoftScrollEdges()
    }

    @ViewBuilder
    private var sheetContent: some View {
        #if os(macOS)
        StatsDetailShell(
            String(localized: "Container Details"),
            systemImage: "shippingbox",
            tint: .blue
        ) {
            containerDetailsList
        }
        #else
        NavigationStack {
            containerDetailsList
            .navigationTitle(Text("Container Details"))
            .navigationBarTitleDisplayMode(.inline)
            .statsSheetCloseToolbar()
        }
        #endif
    }

    private var containerDetailsList: some View {
        List {
            Section(String(localized: "Overview")) {
                InfoRow(title: String(localized: "Name"), value: container.displayName)
                InfoRow(title: String(localized: "Container ID"), value: container.shortID)
                InfoRow(title: String(localized: "Image"), value: container.image)
                InfoRow(title: String(localized: "State"), value: dockerStateTitle(container.state))
                InfoRow(title: String(localized: "Health"), value: dockerHealthTitle(container.health))
                InfoRow(title: String(localized: "Status"), value: container.status)
                InfoRow(title: String(localized: "Running For"), value: container.runningFor)
            }

            if performAction != nil {
                Section(String(localized: "Actions")) {
                    ForEach(availableActions, id: \.self) { action in
                        Button(role: dockerActionRole(action)) {
                            run(action)
                        } label: {
                            HStack {
                                Label(dockerActionTitle(action), systemImage: dockerActionSystemImage(action))
                                Spacer()
                                if activeAction == action {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                        }
                        .disabled(activeAction != nil)
                    }
                }
            }

            Section(String(localized: "Usage")) {
                InfoRow(title: String(localized: "CPU"), value: formatPercent(container.cpuPercent))
                InfoRow(title: String(localized: "Memory"), value: formatDockerMemory(container))
                InfoRow(title: String(localized: "PIDs"), value: optionalInteger(container.pids))
            }

            Section(String(localized: "Network")) {
                InfoRow(title: String(localized: "Received"), value: optionalBytes(container.networkRx))
                InfoRow(title: String(localized: "Sent"), value: optionalBytes(container.networkTx))
            }

            Section(String(localized: "Storage")) {
                InfoRow(title: String(localized: "Read"), value: optionalBytes(container.blockRead))
                InfoRow(title: String(localized: "Write"), value: optionalBytes(container.blockWrite))
            }

            if !container.ports.isEmpty {
                Section(String(localized: "Ports")) {
                    Text(container.ports)
                        .textSelection(.enabled)
                }
            }

            if !container.command.isEmpty {
                Section(String(localized: "Command")) {
                    Text(container.command)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(nil)
                }
            }
        }
    }

    private var availableActions: [DockerContainerAction] {
        if container.isRunning {
            return [.restart, .stop]
        }
        return [.start]
    }

    private func run(_ action: DockerContainerAction) {
        guard let performAction else { return }
        guard activeAction == nil, actionTask == nil else { return }
        activeAction = action
        let currentContainer = container
        actionTask = Task { @MainActor in
            defer {
                actionTask = nil
                activeAction = nil
            }
            do {
                let updatedDocker = try await performAction(action, currentContainer)
                guard !Task.isCancelled else { return }
                onDockerUpdated(updatedDocker)
                if let updatedContainer = updatedDocker.container(matching: currentContainer) {
                    container = updatedContainer
                } else {
                    dismiss()
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }

    private func optionalBytes(_ value: UInt64?) -> String {
        guard let value else { return String(localized: "No live data") }
        return formatBytes(value)
    }

    private func optionalInteger(_ value: Int?) -> String {
        guard let value else { return String(localized: "No live data") }
        return "\(value)"
    }

    private func formatDockerMemory(_ container: DockerContainer) -> String {
        guard let used = container.memoryUsed else { return String(localized: "No live data") }
        return formatUsedCapacity(used, total: container.memoryLimit ?? 0)
    }
}

struct DockerContainerListFooter: View {
    let visibleCount: Int
    let totalCount: Int
    let isFiltered: Bool

    var body: some View {
        if isFiltered {
            Text(String(
                format: String(localized: "%lld of %lld containers"),
                Int64(visibleCount),
                Int64(totalCount)
            ))
        }
    }
}

struct EmptyDockerContainerRow: View {
    let isFiltered: Bool
    let isAvailable: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }

    private var title: String {
        if isFiltered {
            return String(localized: "No Matching Containers")
        }
        return isAvailable ? String(localized: "No Containers") : String(localized: "Docker Unavailable")
    }

    private var message: String {
        if isFiltered {
            return String(localized: "Try a different search or filter.")
        }
        return isAvailable
            ? String(localized: "No containers were reported by Docker.")
            : String(localized: "Docker metrics are unavailable on this server.")
    }
}

extension DockerContainer {
    func matches(_ query: String) -> Bool {
        let fields = [
            id,
            name,
            image,
            command,
            status,
            ports,
            dockerStateTitle(state),
            dockerHealthTitle(health)
        ]

        return fields.contains { field in
            field.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    func hasSameIdentity(as other: DockerContainer) -> Bool {
        let ownKeys = Set([id, shortID, name].map { $0.lowercased() }.filter { !$0.isEmpty })
        let otherKeys = Set([other.id, other.shortID, other.name].map { $0.lowercased() }.filter { !$0.isEmpty })
        return !ownKeys.isDisjoint(with: otherKeys)
    }
}

private extension DockerStats {
    func container(matching container: DockerContainer) -> DockerContainer? {
        containers.first { $0.hasSameIdentity(as: container) }
    }
}

func dockerStatusColor(_ container: DockerContainer) -> Color {
    if container.health == .unhealthy {
        return .red
    }
    switch container.state {
    case .running:
        return .green
    case .restarting:
        return .orange
    case .paused:
        return .yellow
    case .exited, .dead, .removing:
        return .secondary
    case .created, .unknown:
        return .blue
    }
}

func dockerStateTitle(_ state: DockerContainerState) -> String {
    switch state {
    case .running:
        return String(localized: "Running")
    case .exited:
        return String(localized: "Exited")
    case .paused:
        return String(localized: "Paused")
    case .restarting:
        return String(localized: "Restarting")
    case .created:
        return String(localized: "Created")
    case .dead:
        return String(localized: "Dead")
    case .removing:
        return String(localized: "Removing")
    case .unknown:
        return String(localized: "Unknown")
    }
}

func dockerHealthTitle(_ health: DockerHealthStatus) -> String {
    switch health {
    case .healthy:
        return String(localized: "Healthy")
    case .unhealthy:
        return String(localized: "Unhealthy")
    case .starting:
        return String(localized: "Starting")
    case .none:
        return ""
    }
}

func dockerActionTitle(_ action: DockerContainerAction) -> String {
    switch action {
    case .start:
        return String(localized: "Start Container")
    case .stop:
        return String(localized: "Stop Container")
    case .restart:
        return String(localized: "Restart Container")
    }
}

func dockerActionSystemImage(_ action: DockerContainerAction) -> String {
    switch action {
    case .start:
        return "play.fill"
    case .stop:
        return "stop.fill"
    case .restart:
        return "arrow.clockwise"
    }
}

func dockerActionRole(_ action: DockerContainerAction) -> ButtonRole? {
    action == .stop ? .destructive : nil
}
