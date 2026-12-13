import Foundation

/// App-level actions coordinate terminal, Files, and Stats owners without changing their models.
@MainActor
struct SessionListActions {
    let tabManager: TerminalTabManager
    let fileTabs: RemoteFileTabManager
    let fileBrowser: RemoteFileBrowserStore
    var statsTabs: StatsTabManager? = nil
    var statsRuntimeStore: ServerStatsRuntimeStore? = nil

    enum OpenError: Error, Equatable {
        case tabLimit
        case fileTabLimit
    }

    enum Request: Equatable {
        case select(SessionDestination)
        case open(UUID, ConnectionViewTabID)
        case duplicateFile(UUID, UUID)

        var serverID: UUID {
            switch self {
            case .select(let destination): destination.serverID
            case .open(let id, _), .duplicateFile(let id, _): id
            }
        }
    }

    static func validateAccess(
        to id: UUID, view: ConnectionViewTabID, state: TerminalSessionStateStore,
        files: RemoteFileTabManager, stats: StatsTabManager?, available: Set<UUID>, hasProAccess: Bool
    ) throws {
        // A queued open can begin after deletion has already cleared the server's tabs.
        guard available.contains(id) else { throw CancellationError() }
        guard !hasProAccess else { return }
        // Old snapshots can reference deleted servers. Do not discard data during sync.
        let others = available.subtracting([id])
        guard state.serverIdsWithTabs.isDisjoint(with: others),
              !files.tabsByServer.contains(where: { others.contains($0.key) && !$0.value.isEmpty }),
              stats?.serverIdsWithOpenTabs.isDisjoint(with: others) != false else {
            throw OpenError.tabLimit
        }
        if view == .terminal && state.tabs(for: id).count >= FreeTierLimits.maxTabs {
            throw OpenError.tabLimit
        }
        if view == .files && !files.canOpenNewTab(for: id, hasProAccess: false) {
            throw OpenError.fileTabLimit
        }
    }

    @discardableResult
    func perform(
        _ request: Request, for server: Server, appLock: AppLockManager,
        store: StoreManager, servers: ServerManager
    ) async throws -> Bool {
        let id = server.id
        guard request.serverID == id else { return false }
        if !server.connectionMode.supportsSSHServices {
            switch request {
            case .open(_, .terminal), .select(.terminal): break
            default: return false
            }
        }
        // TerminalTabManager checks access after it finishes its own unlock.
        if request != .open(id, .terminal) {
            guard await appLock.ensureServerUnlocked(server), !Task.isCancelled,
                  let current = servers.stateStore.server(withID: id),
                  !servers.isServerLocked(current, hasProAccess: store.allowsProFeatures) else { return false }
        }
        let pro = store.allowsProFeatures
        func check(_ view: ConnectionViewTabID) throws {
            try Self.validateAccess(
                to: id, view: view, state: tabManager.sessionState, files: fileTabs, stats: statsTabs,
                available: Set(servers.servers.map(\.id)), hasProAccess: pro
            )
        }
        let source: RemoteFileTab?
        switch request {
        case .select(let destination): return select(destination)
        case .open(_, .terminal):
            let tab = try await tabManager.openTab(for: server)
            return select(.terminal(serverID: id, tabID: tab.id))
        case .open(_, .stats):
            if let tab = statsTabs?.tab(for: id) { return select(.stats(serverID: id, tabID: tab.id)) }
            try check(.stats)
            #if os(iOS)
            tabManager.sessionState.selectView(.stats, for: id)
            return true
            #else
            guard let tab = statsTabs?.openTab(for: id) else { return false }
            return select(.stats(serverID: id, tabID: tab.id))
            #endif
        case .open(_, .files): source = nil
        case .duplicateFile(_, let tabID):
            guard let tab = fileTabs.tabs(for: id).first(where: { $0.id == tabID }) else { return false }
            source = tab
        }
        let state = tabManager.sessionState
        try check(.files)
        let tab: RemoteFileTab?
        if let source {
            tab = fileTabs.duplicateTab(source, hasProAccess: pro)
        } else {
            let path = state.selectedTab(for: id).flatMap { state.paneState(for: $0.focusedPaneId)?.workingDirectory }
            tab = fileTabs.openTab(for: server, seedPath: path, hasProAccess: pro)
        }
        guard let tab else { throw OpenError.fileTabLimit }
        fileBrowser.prepareNewTab(tab, duplicating: source)
        return select(.files(serverID: id, tabID: tab.id))
    }

    /// Keyboard navigation and dragging only need identity and order, never pane or file details.
    func orderedDestinations(for server: Server, order: SessionTabOrder) -> [SessionDestination] {
        let id = server.id
        var tabs: [(destination: SessionDestination, createdAt: Date)] = tabManager.sessionState.tabs(for: id).map {
            (.terminal(serverID: id, tabID: $0.id), $0.createdAt)
        }
        if server.connectionMode.supportsSSHServices {
            for tab in fileTabs.tabs(for: id) {
                tabs.append((.files(serverID: id, tabID: tab.id), tab.createdAt))
            }
            if let tab = statsTabs?.tab(for: id) {
                tabs.append((.stats(serverID: id, tabID: tab.id), tab.createdAt))
            }
        }
        return order.ordered(tabs, for: id) { ($0.destination.tabID, $0.createdAt) }.map { $0.destination }
    }

    /// Select existing state only. Stale list rows must never create a replacement session.
    @discardableResult
    func select(_ destination: SessionDestination) -> Bool {
        switch destination {
        case .terminal(let serverID, let tabID):
            guard tabManager.sessionState.tabs(for: serverID).contains(where: { $0.id == tabID }) else { return false }
            tabManager.sessionState.selectTab(tabID, for: serverID)
        case .files(let serverID, let tabID):
            guard let tab = fileTabs.tabs(for: serverID).first(where: { $0.id == tabID }) else { return false }
            fileTabs.selectTab(tab)
        case .stats(let serverID, let tabID):
            guard statsTabs?.tab(for: serverID)?.id == tabID else { return false }
        }
        tabManager.sessionState.selectView(destination.view, for: destination.serverID)
        return true
    }

    func close(_ destination: SessionDestination) {
        let serverID = destination.serverID
        switch destination {
        case .terminal(_, let tabID):
            if let tab = tabManager.sessionState.tabs(for: serverID).first(where: { $0.id == tabID }) {
                tabManager.closeTab(tab)
            }
        case .files(_, let tabID):
            if let tab = fileTabs.tabs(for: serverID).first(where: { $0.id == tabID }),
               let removed = fileTabs.closeTab(tab) {
                fileBrowser.removeState(for: removed.id)
            }
        case .stats(_, let tabID):
            if statsTabs?.tab(for: serverID)?.id == tabID {
                _ = statsTabs?.closeTab(for: serverID)
                statsRuntimeStore?.releaseCollector(for: serverID)
            }
        }
        reconcileSelectedViewIfNeeded(for: serverID)
    }

    func disconnect(serverID: UUID) {
        statsTabs?.disconnect(serverId: serverID)
        statsRuntimeStore?.releaseCollector(for: serverID)
        for tab in fileTabs.tabs(for: serverID) {
            fileBrowser.removeState(for: tab.id)
        }
        fileBrowser.disconnect(serverId: serverID)
        fileTabs.disconnect(serverId: serverID)
        tabManager.disconnectServer(serverID)
    }

    private func reconcileSelectedViewIfNeeded(for serverID: UUID) {
        guard statsTabs != nil else { return }
        let currentView = tabManager.connectionViewSelections.selection(for: serverID)
        let hasCurrentViewTab: Bool
        switch currentView {
        case .terminal:
            hasCurrentViewTab = !tabManager.sessionState.tabs(for: serverID).isEmpty
        case .files:
            hasCurrentViewTab = !fileTabs.tabs(for: serverID).isEmpty
        case .stats:
            hasCurrentViewTab = statsTabs?.hasOpenTab(for: serverID) == true
        case nil:
            hasCurrentViewTab = false
        }
        guard !hasCurrentViewTab else { return }

        if !tabManager.sessionState.tabs(for: serverID).isEmpty {
            tabManager.sessionState.selectView(.terminal, for: serverID)
        } else if !fileTabs.tabs(for: serverID).isEmpty {
            tabManager.sessionState.selectView(.files, for: serverID)
        } else if statsTabs?.hasOpenTab(for: serverID) == true {
            tabManager.sessionState.selectView(.stats, for: serverID)
        }
    }
}
