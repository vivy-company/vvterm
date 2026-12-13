import Combine
import Foundation
import os.log

extension RemoteFileBrowserStore {
    func removeState(for tabId: UUID) {
        removeRuntimeState(for: tabId)
        persistedStates.removeValue(forKey: tabId.uuidString)
        persistStates()
    }

    func removeRuntimeState(for tabId: UUID) {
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

    func goUp(in tab: RemoteFileTab, server: Server) async {
        guard tab.serverId == server.id else { return }
        let currentPath = currentPath(for: tab)
        let parentPath = RemoteFilePath.parent(of: currentPath)
        guard parentPath != currentPath else { return }
        await loadDirectory(path: parentPath, in: tab, server: server)
    }

    func loadDirectory(path: String, in tab: RemoteFileTab, server: Server) async {
        guard tab.serverId == server.id else { return }

        linkedPathTasks.removeValue(forKey: tab.id)?.cancel()
        let normalizedPath = RemoteFilePath.normalize(path)
        let requestID = UUID()
        cleanupPreviewArtifact(for: state(for: tab).viewerPayload)

        updateState(for: tab) { state in
            state.directoryPhase.begin(requestID: requestID)
            state.viewerPhase = .idle
        }

        do {
            let snapshot = try await directorySnapshot(path: normalizedPath, for: server)
            applyDirectorySnapshot(snapshot, to: tab, requestID: requestID)
        } catch {
            guard failDirectoryRequest(requestID, for: tab, error: error) else { return }
            logger.error("Directory load failed [path: \(normalizedPath, privacy: .private(mask: .hash))] [error: \(LogPrivacy.errorClass(error), privacy: .public)]")
        }
    }

    func resolveInitialDirectorySnapshot(
        for server: Server,
        tab: RemoteFileTab,
        initialPath: String?
    ) async throws -> DirectorySnapshot {
        for path in initialDirectoryCandidates(for: server, tab: tab, initialPath: initialPath) {
            do {
                return try await directorySnapshot(path: path, for: server)
            } catch {
                logger.debug("Skipping initial browser path [path: \(path, privacy: .private(mask: .hash))] [error: \(LogPrivacy.errorClass(error), privacy: .public)]")
            }
        }

        let homePath = try await withRemoteFileService(for: server) { service in
            try await service.resolveHomeDirectory()
        }
        return try await directorySnapshot(path: homePath, for: server)
    }

    func initialDirectoryCandidates(
        for server: Server,
        tab: RemoteFileTab,
        initialPath: String?
    ) -> [String] {
        let persistedPath = persistedState(for: tab.id).lastVisitedPath
        let workingDirectory = bestWorkingDirectory(for: server.id)
        var seenPaths = Set<String>()

        return [
            persistedPath,
            tab.lastKnownPath,
            initialPath,
            tab.seedPath,
            workingDirectory
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .map { RemoteFilePath.normalize($0) }
        .filter { seenPaths.insert($0).inserted }
    }

    private func directorySnapshot(path: String, for server: Server) async throws -> DirectorySnapshot {
        let normalizedPath = RemoteFilePath.normalize(path)
        let listedEntries = try await withRemoteFileService(for: server) { service in
            try await service.listDirectory(at: normalizedPath, maxEntries: Self.directoryEntryLimit + 1)
        }
        let listing = Self.cappedDirectoryListing(listedEntries)
        let filesystemStatus = try? await withRemoteFileService(for: server) { service in
            try await service.fileSystemCapacity(at: normalizedPath).status
        }
        return DirectorySnapshot(
            path: normalizedPath,
            entries: listing.entries,
            isTruncated: listing.isTruncated,
            filesystemStatus: filesystemStatus
        )
    }

    static func cappedDirectoryListing(
        _ entries: [RemoteFileEntry],
        limit: Int = directoryEntryLimit
    ) -> (entries: [RemoteFileEntry], isTruncated: Bool) {
        guard limit > 0 else {
            return ([], !entries.isEmpty)
        }

        return (Array(entries.prefix(limit)), entries.count > limit)
    }

    func applyDirectorySnapshot(_ snapshot: DirectorySnapshot, to tab: RemoteFileTab, requestID: UUID) {
        var didApply = false
        guard updateExistingState(for: tab, mutation: { state in
            guard state.directoryPhase.complete(requestID: requestID) else { return }
            state.currentPath = snapshot.path
            state.entries = snapshot.entries
            state.isDirectoryTruncated = snapshot.isTruncated
            state.filesystemStatus = snapshot.filesystemStatus
            didApply = true
        }) else { return }
        if didApply {
            persistState(for: tab.id)
        }
    }

    @discardableResult
    func failDirectoryRequest(_ requestID: UUID, for tab: RemoteFileTab, error: Error) -> Bool {
        var didFail = false
        guard updateExistingState(for: tab, mutation: { state in
            didFail = state.directoryPhase.fail(
                requestID: requestID,
                error: RemoteFileBrowserError.map(error)
            )
        }) else { return false }
        return didFail
    }

    func selectFile(_ entry: RemoteFileEntry, in tab: RemoteFileTab) {
        focus(entry, in: tab)
    }

    func withRemoteFileService<T: Sendable>(
        for server: Server,
        operation: @MainActor @escaping @Sendable (any RemoteFileService) async throws -> T
    ) async throws -> T {
        guard let remoteFileServiceAdapter else {
            throw RemoteFileBrowserError.disconnected
        }
        return try await remoteFileServiceAdapter.withService(for: server, operation: operation)
    }

    func bestWorkingDirectory(for serverId: UUID) -> String? {
        workingDirectoryProvider(serverId)
    }

    func updateState(for tab: RemoteFileTab, mutation: (inout BrowserState) -> Void) {
        updateState(for: tab.id, serverId: tab.serverId, mutation: mutation)
    }

    func updateState(for tabId: UUID, serverId: UUID, mutation: (inout BrowserState) -> Void) {
        var state = states[tabId] ?? BrowserState(serverId: serverId, persisted: persistedState(for: tabId))
        mutation(&state)
        states[tabId] = state
    }

    @discardableResult
    func updateExistingState(for tab: RemoteFileTab, mutation: (inout BrowserState) -> Void) -> Bool {
        guard var state = states[tab.id], state.serverId == tab.serverId else { return false }
        mutation(&state)
        states[tab.id] = state
        return true
    }

    func server(for serverId: UUID) -> Server? {
        serverProvider(serverId)
    }

    func setPendingToolbarCommand(_ command: ToolbarCommand?) {
        pendingToolbarCommand = command
    }
}

extension String {
    var nonEmptyString: String? {
        isEmpty ? nil : self
    }
}
