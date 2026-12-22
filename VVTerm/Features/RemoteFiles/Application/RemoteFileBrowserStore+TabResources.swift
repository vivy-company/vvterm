import Foundation

extension RemoteFileBrowserStore {
    func removeState(for tabId: UUID) {
        removeRuntimeState(for: tabId)
        persistedStates.removeValue(forKey: tabId.uuidString)
        persistStates()
    }

    func removeRuntimeState(for tabId: UUID) {
        capacityTasks.removeValue(forKey: tabId)?.cancel()
        linkedPathTasks.removeValue(forKey: tabId)?.cancel()
        operationCoordinatorsByTabID.removeValue(forKey: tabId)?.cancelAll()
        temporaryTransferURLsByTabID.removeValue(forKey: tabId)?
            .forEach(temporaryStorage.removeItem)
        temporaryStorage.removePreviewArtifact(for: states[tabId]?.viewerPayload)
        states.removeValue(forKey: tabId)

        if pendingToolbarCommand?.tabId == tabId {
            pendingToolbarCommand = nil
        }
    }

    func disconnect(serverId: UUID) {
        var affectedTabIDs = Set(
            states.compactMap { tabId, state in
                state.serverId == serverId ? tabId : nil
            }
        )

        for (id, coordinator) in operationCoordinatorsByTabID where coordinator.serverID == serverId {
            affectedTabIDs.insert(id)
        }
        for tabId in affectedTabIDs {
            removeRuntimeState(for: tabId)
        }

        remoteFileServiceAdapter?.disconnect(serverId: serverId)
    }

    func owns(_ coordinator: RemoteFileOperationCoordinator, for tabID: UUID) -> Bool {
        operationCoordinatorsByTabID[tabID] === coordinator
    }

    func operationCoordinator(
        for tab: RemoteFileTab,
        server: Server
    ) -> RemoteFileOperationCoordinator {
        precondition(tab.serverId == server.id)
        if let coordinator = operationCoordinatorsByTabID[tab.id] {
            return coordinator
        }
        let coordinator = RemoteFileOperationCoordinator(
            server: server,
            securityApprovalActions: securityApprovalActions
        )
        operationCoordinatorsByTabID[tab.id] = coordinator
        return coordinator
    }

    func makeTemporaryTransferFileURL(
        for entry: RemoteFileEntry,
        in tab: RemoteFileTab
    ) throws -> URL {
        let url = try temporaryStorage.makeTransferFileURL(for: entry)
        temporaryTransferURLsByTabID[tab.id, default: []].insert(url)
        return url
    }

    func removeTemporaryTransferFile(at url: URL, in tab: RemoteFileTab) {
        temporaryTransferURLsByTabID[tab.id]?.remove(url)
        if temporaryTransferURLsByTabID[tab.id]?.isEmpty == true {
            temporaryTransferURLsByTabID[tab.id] = nil
        }
        temporaryStorage.removeItem(at: url)
    }

    func prepareDragExport(for entry: RemoteFileEntry, server: Server) async throws -> URL {
        try await temporaryStorage.prepareDragExport(for: entry) { [weak self] temporaryURL in
            guard let self else { throw CancellationError() }
            try await downloadItem(entry, to: temporaryURL, server: server)
        }
    }
}
