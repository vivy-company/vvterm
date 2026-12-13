import Combine
import Foundation
import os.log

extension TerminalSessionStateStore {
    @discardableResult
    func createSplitPane(
        in tab: TerminalTab,
        paneId: UUID,
        placement: TerminalSplitPlacement,
        remoteSessionStatus: RemoteSessionStatus
    ) -> UUID? {
        guard let currentTab = self.tab(id: tab.id, for: tab.serverId) else { return nil }

        let paneExists = currentTab.layout?.findPane(paneId)
            ?? (currentTab.rootPaneId == paneId)
        guard paneExists else { return nil }

        let newPaneId = UUID()
        var newState = TerminalPaneState(
            paneId: newPaneId,
            tabId: currentTab.id,
            serverId: currentTab.serverId
        )
        newState.workingDirectory = paneState(for: paneId)?.workingDirectory
        newState.seedPaneId = paneId
        newState.remoteSessionStatus = remoteSessionStatus
        paneStates[newPaneId] = newState

        let sourceNode = TerminalSplitNode.leaf(paneId: paneId)
        let newNode = TerminalSplitNode.leaf(paneId: newPaneId)
        let newSplit = TerminalSplitNode.split(.init(
            direction: placement.direction,
            ratio: 0.5,
            left: placement.insertsBeforeSource ? newNode : sourceNode,
            right: placement.insertsBeforeSource ? sourceNode : newNode
        ))

        var updatedTab = currentTab
        updatedTab.layout = currentTab.layout?
            .replacingPane(paneId, with: newSplit)
            .equalized() ?? newSplit
        updatedTab.focusedPaneId = newPaneId
        replaceTab(updatedTab)
        return newPaneId
    }

    func removePane(in tab: TerminalTab, paneId: UUID) -> TerminalSessionPaneRemoval? {
        guard let currentTab = self.tab(id: tab.id, for: tab.serverId) else { return nil }
        let paneExists = currentTab.layout?.findPane(paneId)
            ?? (currentTab.rootPaneId == paneId)
        guard paneExists else { return nil }

        guard currentTab.paneCount > 1 else {
            return .closeTab(currentTab)
        }
        guard let currentLayout = currentTab.layout,
              let newLayout = currentLayout.removingPane(paneId) else { return nil }

        var updatedTab = currentTab
        updatedTab.layout = newLayout.equalized()
        if updatedTab.focusedPaneId == paneId {
            let oldPanes = currentLayout.allPaneIds()
            let newPanes = newLayout.allPaneIds()
            if let closedIndex = oldPanes.firstIndex(of: paneId), !newPanes.isEmpty {
                updatedTab.focusedPaneId = newPanes[min(closedIndex, newPanes.count - 1)]
            } else {
                updatedTab.focusedPaneId = newPanes.first ?? currentTab.rootPaneId
            }
        }
        replaceTab(updatedTab)
        return .removed(
            paneId: paneId,
            paneState: paneStates.removeValue(forKey: paneId),
            updatedTab: updatedTab
        )
    }

    @discardableResult
    func replaceTab(_ tab: TerminalTab) -> Bool {
        guard var serverTabs = tabsByServer[tab.serverId],
              let index = serverTabs.firstIndex(where: { $0.id == tab.id }) else { return false }
        serverTabs[index] = tab
        tabsByServer[tab.serverId] = serverTabs
        return true
    }

    @discardableResult
    func focusPane(in tab: TerminalTab, paneId: UUID) -> TerminalTab? {
        guard var currentTab = self.tab(id: tab.id, for: tab.serverId),
              currentTab.allPaneIds.contains(paneId),
              currentTab.focusedPaneId != paneId else { return nil }
        currentTab.focusedPaneId = paneId
        replaceTab(currentTab)
        return currentTab
    }

    @discardableResult
    func updateSplitRatio(
        in tab: TerminalTab,
        node: TerminalSplitNode,
        ratio: Double
    ) -> TerminalTab? {
        guard ratio.isFinite,
              var currentTab = self.tab(id: tab.id, for: tab.serverId),
              let currentLayout = currentTab.layout else { return nil }
        currentTab.layout = currentLayout.replacingNode(
            node,
            with: node.withUpdatedRatio(ratio)
        )
        replaceTab(currentTab)
        return currentTab
    }

    @discardableResult
    func equalizeSplitLayout(in tab: TerminalTab) -> TerminalTab? {
        guard var currentTab = self.tab(id: tab.id, for: tab.serverId),
              let currentLayout = currentTab.layout else { return nil }
        currentTab.layout = currentLayout.equalized()
        replaceTab(currentTab)
        return currentTab
    }

    @discardableResult
    func selectAdjacentPane(
        in tab: TerminalTab,
        paneId: UUID
    ) -> TerminalTab? {
        guard var currentTab = self.tab(id: tab.id, for: tab.serverId),
              currentTab.allPaneIds.contains(paneId) else { return nil }
        currentTab.focusedPaneId = paneId
        replaceTab(currentTab)
        return currentTab
    }

    @discardableResult
    func moveDivider(
        in tab: TerminalTab,
        direction: TerminalSplitResizeDirection
    ) -> TerminalTab? {
        guard var currentTab = self.tab(id: tab.id, for: tab.serverId),
              let layout = currentTab.layout,
              let updatedLayout = layout.movingDivider(
                  near: currentTab.focusedPaneId,
                  direction: direction
              ) else { return nil }
        currentTab.layout = updatedLayout
        replaceTab(currentTab)
        return currentTab
    }

    func setPaneState(_ paneState: TerminalPaneState) {
        guard paneStates[paneState.paneId] != paneState else { return }
        paneStates[paneState.paneId] = paneState
    }

    @discardableResult
    func updatePane(
        _ paneId: UUID,
        persist: Bool = false,
        _ mutation: (inout TerminalPaneState) -> Void
    ) -> Bool {
        guard var paneState = paneStates[paneId] else { return false }
        let previousState = paneState
        mutation(&paneState)
        guard paneState != previousState else { return false }
        paneStates[paneId] = paneState
        if persist {
            schedulePersist()
        }
        return true
    }

    func setStartupActionReplayPending(
        _ isPending: Bool,
        for paneId: UUID
    ) {
        let didChange = updatePane(paneId) {
            $0.startupActionReplayPending = isPending
        }
        guard didChange else { return }
        persistNow()
    }

    func markStartupActionCompleted(for paneId: UUID) {
        let didChange = updatePane(paneId) {
            $0.disconnectReason = .startupActionCompleted
            $0.startupActionReplayPending = false
        }
        guard didChange else { return }
        persistNow()
    }

    func requestPersistence() {
        schedulePersist()
    }

    func persistNow() {
        persistTask?.cancel()
        persistTask = nil
        persistSnapshot()
    }

    func prepareForApplicationTermination() -> Set<UUID> {
        persistTask?.cancel()
        persistTask = nil
        persistSnapshot()
        let ids = paneIds
        for paneId in ids {
            updatePane(paneId) { state in
                state.disconnectReason = .transportInterrupted
                state.connectionState = .disconnected
            }
        }
        return ids
    }

    private func makeServerSnapshots() -> [TerminalTabsSnapshot.ServerSnapshot] {
        tabsByServer.compactMap { serverId, tabs in
            guard !tabs.isEmpty else { return nil }
            return TerminalTabsSnapshot.ServerSnapshot(
                serverId: serverId,
                tabs: tabs.map {
                    TerminalTabsSnapshot.TabSnapshot(
                        from: $0,
                        paneStates: paneStates,
                        remoteSessionResolver: remoteSessionResolver
                    )
                },
                selectedTabId: selectedTabByServer[serverId],
                selectedView: connectionViewSelections.selection(for: serverId)?.rawValue
            )
        }
    }

    private func makeSnapshot() -> TerminalTabsSnapshot {
        TerminalTabsSnapshot(servers: makeServerSnapshots())
    }

    private func makeRestoredPaneStates(
        from tabsByServer: [UUID: [TerminalTab]],
        snapshotsByTabId: [UUID: TerminalTabsSnapshot.TabSnapshot]
    ) -> [UUID: TerminalPaneState] {
        var restoredPaneStates: [UUID: TerminalPaneState] = [:]
        for tabs in tabsByServer.values {
            for tab in tabs {
                for paneId in tab.allPaneIds {
                    var paneState = TerminalPaneState(
                        paneId: paneId,
                        tabId: tab.id,
                        serverId: tab.serverId
                    )
                    paneState.connectionState = .disconnected
                    paneState.markConnectionEstablished()
                    if !remoteSessionResolver.isEnabled(for: tab.serverId) {
                        paneState.remoteSessionStatus = .off
                    }
                    paneState.presentationOverrides = snapshotsByTabId[tab.id]?
                        .panePresentationOverrides?[paneId] ?? .empty
                    paneState.disconnectReason = snapshotsByTabId[tab.id]?
                        .paneDisconnectReasons?[paneId]
                    paneState.remoteSessionResumeContext = snapshotsByTabId[tab.id]?
                        .remoteSessionResumeContexts?[paneId]
                    paneState.startupActionReplayPending = snapshotsByTabId[tab.id]?
                        .startupActionReplayPendingPaneIds?
                        .contains(paneId) == true
                    restoredPaneStates[paneId] = paneState
                }
            }
        }
        return restoredPaneStates
    }

    private func applyRestoredSnapshot(_ snapshot: TerminalTabsSnapshot) {
        var restoredTabsByServer: [UUID: [TerminalTab]] = [:]
        var restoredSelectedTabs: [UUID: UUID] = [:]
        var restoredSelectedViews: [UUID: ConnectionViewTabID] = [:]
        var snapshotsByTabId: [UUID: TerminalTabsSnapshot.TabSnapshot] = [:]

        for server in snapshot.servers {
            for tabSnapshot in server.tabs {
                snapshotsByTabId[tabSnapshot.id] = tabSnapshot
            }
            let tabs = server.tabs.map { $0.toTerminalTab() }
            guard !tabs.isEmpty else { continue }
            restoredTabsByServer[server.serverId] = tabs
            let selected = server.selectedTabId.flatMap { selectedTabId in
                tabs.contains { $0.id == selectedTabId } ? selectedTabId : nil
            } ?? tabs[0].id
            restoredSelectedTabs[server.serverId] = selected
            if let view = server.selectedView.flatMap(ConnectionViewTabID.init(rawValue:)) {
                restoredSelectedViews[server.serverId] = view
            }
        }

        tabsByServer = restoredTabsByServer
        selectedTabByServer = restoredSelectedTabs
        connectionViewSelections.restore(restoredSelectedViews)
        var restoredAttachments: [UUID: TerminalRemoteSessionAttachmentState] = [:]
        for tabSnapshot in snapshotsByTabId.values {
            for (paneId, attachment) in tabSnapshot.remoteSessionAttachments ?? [:] {
                restoredAttachments[paneId] = attachment
            }
        }
        remoteSessionResolver.restoreAttachments(restoredAttachments)
        paneStates = makeRestoredPaneStates(
            from: restoredTabsByServer,
            snapshotsByTabId: snapshotsByTabId
        )
    }

    func schedulePersist() {
        guard !isRestoring else { return }
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.persistSnapshot()
        }
    }

    private func persistSnapshot() {
        do {
            let data = try JSONEncoder().encode(makeSnapshot())
            snapshotStore.saveSnapshotData(data)
        } catch {
            logger.error("Failed to persist tabs snapshot: \(error.localizedDescription)")
        }
    }

    func restoreSnapshot() {
        guard let data = snapshotStore.loadSnapshotData() else { return }
        do {
            let snapshot = try JSONDecoder().decode(TerminalTabsSnapshot.self, from: data)
            isRestoring = true
            applyRestoredSnapshot(snapshot)
        } catch {
            logger.error("Failed to restore tabs snapshot: \(error.localizedDescription)")
        }
        isRestoring = false
    }

    #if DEBUG
    func persistAndRestoreSnapshotForTesting() {
        persistTask?.cancel()
        persistTask = nil
        persistSnapshot()
        remoteSessionResolver.clearAllAttachmentState()
        restoreSnapshot()
    }

    func snapshotDataForTesting() throws -> Data {
        try JSONEncoder().encode(makeSnapshot())
    }

    func resetForTesting() {
        persistTask?.cancel()
        persistTask = nil
        isRestoring = true
        tabsByServer.removeAll()
        selectedTabByServer.removeAll()
        paneStates.removeAll()
        connectionViewSelections.resetForTesting()
        isRestoring = false
        snapshotStore.removeSnapshotData()
    }
    #endif
}
