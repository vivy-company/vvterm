import Foundation

/// App-level actions coordinate terminal, Files, and Stats owners without changing their models.
@MainActor
struct SessionListActions {
    let tabManager: TerminalTabManager
    let fileTabs: RemoteFileTabManager
    let fileBrowser: RemoteFileBrowserStore
    var statsTabs: StatsTabManager? = nil
    var statsRuntimeStore: ServerStatsRuntimeStore? = nil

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
