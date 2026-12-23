import Foundation

struct SessionListEntry: Identifiable {
    let id: SessionDestination
    let title: String
    let createdAt: Date
    let panes: [Pane]
    let fileStatus: SessionConnectionStatus?
    let path: String?

    struct Pane: Identifiable {
        let id: UUID
        let title: String
        let status: SessionConnectionStatus
        let transport: ShellTransport
        let remoteSession: String

        static func transport(for state: TerminalPaneState?, server: Server) -> ShellTransport {
            let transport = state?.activeTransport ?? .ssh
            // The runtime resets to SSH when detached. ET has no SSH fallback.
            if transport == .ssh, state?.connectionState.isConnected != true, server.connectionMode == .eternalTerminal {
                return .eternalTerminal
            }
            return transport
        }
    }

    var statuses: [SessionConnectionStatus] {
        (fileStatus.map { [$0] } ?? panes.map(\.status)).reduce(into: []) {
            if !$0.contains($1) { $0.append($1) }
        }
    }
    var statusLabel: String { statuses.map(\.label).joined(separator: " · ") }
    var statusIndicator: SessionConnectionStatus.Indicator {
        statuses.map(\.indicator).max { $0.rawValue < $1.rawValue } ?? .disconnected
    }

    static func entries(server: Server, tabManager: TerminalTabManager,
                        fileTabs: RemoteFileTabManager, fileBrowser: RemoteFileBrowserStore,
                        statsTabs: StatsTabManager? = nil, order: SessionTabOrder = SessionTabOrder()) -> [Self] {
        let backend = tabManager.remoteSessionCoordinator.backendMetadata.first {
            $0.identifier == server.remoteSessionBackendIdentifier
        }?.displayName ?? server.remoteSessionBackendIdentifier.rawValue
        let terminals = tabManager.sessionState.tabs(for: server.id).enumerated().map { index, tab in
            let title = tabManager.titleStore.displayTitle(for: tab)
            return Self(id: .terminal(serverID: server.id, tabID: tab.id),
                 title: title == server.name
                    ? LocalizedFormat.string("Terminal tab %lld", Int64(index) + 1) : title, createdAt: tab.createdAt,
                 panes: tab.allPaneIds.map { paneID in
                     let state = tabManager.sessionState.paneState(for: paneID)
                     let status = state.map {
                         SessionConnectionStatus(
                             pane: $0,
                             hasResumeCheckpoint: tabManager.transportCoordinator.hasEternalTerminalCheckpoint(for: paneID)
                                 || tabManager.transportCoordinator.hasMoshCheckpoint(for: paneID)
                         )
                     }
                     return Pane(id: paneID,
                                 title: tabManager.titleStore.displayTitle(forPane: paneID, fallback: tab.title) ?? tab.title,
                                 status: status ?? .ended,
                                 transport: Pane.transport(for: state, server: server),
                                 remoteSession: (state?.remoteSessionStatus ?? .off).shortLabel(backendName: backend))
                 }, fileStatus: nil, path: nil)
        }
        guard server.connectionMode.supportsSSHServices else { return order.ordered(terminals, for: server.id) }
        let files = fileTabs.tabs(for: server.id).map { tab in
            let state = fileBrowser.state(for: tab)
            let path = state.currentPath ?? tab.lastKnownPath ?? tab.seedPath
            let status: SessionConnectionStatus
            switch state.directoryPhase {
            case .notLoaded, .loaded: status = .ready
            case .loading: status = .loading
            case .failed(let error, _), .failedLink(_, let error): status = .failed(error.localizedDescription)
            }
            // A cached directory is not proof of a live SFTP connection.
            return Self(id: .files(serverID: server.id, tabID: tab.id),
                        title: path ?? String(localized: "Files"), createdAt: tab.createdAt,
                        panes: [], fileStatus: status, path: path)
        }
        let stats: [Self]
        if let statsTab = statsTabs?.tab(for: server.id) {
            stats = [
                Self(
                    id: .stats(serverID: server.id, tabID: statsTab.id),
                    title: String(localized: "Activity Monitor"),
                    createdAt: statsTab.createdAt,
                    panes: [],
                    fileStatus: .ready,
                    path: nil
                )
            ]
        } else {
            stats = []
        }
        return order.ordered(terminals + files + stats, for: server.id)
    }

    static func serverStatusIndicator(for entries: [Self]) -> SessionConnectionStatus.Indicator? {
        guard !entries.isEmpty else { return nil }
        let indicators = Set(entries.map(\.statusIndicator))
        if indicators.contains(.failed) { return .failed }
        if indicators.contains(.busy) { return .busy }
        if indicators.contains(.connected) { return .connected }
        if indicators.contains(.ready) { return .ready }
        return .disconnected
    }
}
