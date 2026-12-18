import Foundation
import os.log

extension ServerRemoteSyncCoordinator {
    @discardableResult
    func beginLoadingIfNeeded() -> Task<Void, Never>? {
        if let activeLoad {
            return activeLoad.task
        }

        guard activeRecovery == nil, stateStore.ambiguousCloudRecovery == nil else {
            logger.info("Automatic CloudKit load is paused for a recovery decision")
            return nil
        }

        guard stateStore.isSyncEnabled else {
            logger.info("iCloud sync disabled; using local data only")
            stateStore.createInitialWorkspaceForLocalUseIfNeeded()
            stateStore.refreshFreePlanGeneration(persistCurrentIfNeeded: true)
            return nil
        }

        let operationID = stateStore.startLoading(operationID: dependencies.makeID())
        let generation = LoadGeneration()
        let remoteRepository = dependencies.remoteRepository
        let shouldForceFullFetch = stateStore.shouldForceRemoteFullFetchForBootstrap
        let task = Task { [weak self, remoteRepository] in
            do {
                let changes = try await remoteRepository.fetchServerChanges(
                    forceFullFetch: shouldForceFullFetch
                )
                guard !Task.isCancelled else { return }
                try await self?.completeLoad(
                    changes,
                    operationID: operationID,
                    generation: generation
                )
            } catch is CancellationError {
                self?.finishCancelledLoad(
                    operationID: operationID,
                    generation: generation
                )
            } catch {
                guard !Task.isCancelled else { return }
                await self?.failLoad(
                    error,
                    operationID: operationID,
                    generation: generation
                )
            }
        }
        activeLoad = ActiveLoad(
            operationID: operationID,
            generation: generation,
            task: task
        )
        return task
    }

    func invalidateActiveLoad() {
        guard let activeLoad else { return }
        self.activeLoad = nil
        activeLoad.task.cancel()
        stateStore.finishLoading(operationID: activeLoad.operationID)
    }

    func consumeScheduledMutationDrainRequest() -> Bool {
        guard scheduledMutationDrainRequested else {
            scheduledMutationDrainTask = nil
            return false
        }
        scheduledMutationDrainRequested = false
        return true
    }

    func acceptsLoad(_ generation: LoadGeneration) -> Bool {
        stateStore.isSyncEnabled && activeLoad?.generation === generation
    }

    private func completeLoad(
        _ fetchedChanges: ServerRemoteChanges,
        operationID: UUID,
        generation: LoadGeneration
    ) async throws {
        guard !Task.isCancelled, acceptsLoad(generation) else { return }
        guard !stateStore.shouldForceRemoteFullFetchForBootstrap
                || fetchedChanges.isFullFetch else {
            throw AuthoritativeServerResyncError.incompleteSnapshot
        }
        var mustRestorePersistedCollections = true
        defer {
            if mustRestorePersistedCollections {
                stateStore.restorePersistedCollections()
            }
        }
        guard let backfillResult = try await backfillMissingLocalRecordsIfNeeded(
            for: fetchedChanges,
            generation: generation
        ) else { return }
        guard !Task.isCancelled, acceptsLoad(generation) else { return }
        let changes = backfillResult.changes

        let pendingMutations = try dependencies.syncRepository.pendingServerMutations()
        if stateStore.automaticFullFetchNeedsRecovery(
            changes,
            pendingMutations: pendingMutations
        ) {
            try stateStore.preserveAmbiguousCloudRecoveryBackup()
            throw AmbiguousCloudRecoveryError.fullFetchNeedsDecision
        }

        logger.info(
            "CloudKit returned \(changes.workspaces.count) workspaces, \(changes.servers.count) servers (full fetch: \(changes.isFullFetch))"
        )

        let previousServers = stateStore.servers
        stateStore.applyRemoteChanges(
            changes,
            canReplaceLocalState: backfillResult.canReplaceLocalState
        )
        try reconcilePendingServerAndWorkspaceUpsertsAgainstRemote(changes)
        try applyPendingSyncOverlay()
        try repairOrphanedServers()
        try await resolveInitialWorkspaceIfNeeded(
            after: changes,
            generation: generation
        )
        let deletedServers = serversRemovedFrom(previousServers)

        guard !Task.isCancelled, acceptsLoad(generation) else { return }

        do {
            try stateStore.persistCurrentCollectionsForRemoteAcceptance()
        } catch {
            stateStore.restorePersistedCollections()
            mustRestorePersistedCollections = false
            await failLoad(error, operationID: operationID, generation: generation)
            return
        }
        mustRestorePersistedCollections = false
        cleanLocalData(for: deletedServers)
        guard !Task.isCancelled, acceptsLoad(generation) else { return }
        stateStore.refreshFreePlanGeneration(persistCurrentIfNeeded: true)
        guard !Task.isCancelled, acceptsLoad(generation) else { return }
        do {
            try dependencies.remoteRepository.acceptServerChanges(changes.checkpoint)
        } catch {
            await failLoad(error, operationID: operationID, generation: generation)
            return
        }
        stateStore.completeInitialWorkspaceBootstrap(after: changes)

        guard !Task.isCancelled, acceptsLoad(generation) else { return }
        await drainPendingMutations()
        guard !Task.isCancelled, acceptsLoad(generation) else { return }

        logger.info(
            "Loaded \(self.stateStore.workspaces.count) workspaces and \(self.stateStore.servers.count) servers from CloudKit"
        )
        finishActiveLoad(operationID: operationID, generation: generation)
    }

    func serversRemovedFrom(_ previousServers: [Server]) -> [Server] {
        let retainedServerIDs = Set(stateStore.servers.map(\.id))
        return previousServers.filter { !retainedServerIDs.contains($0.id) }
    }

    func cleanLocalData(for removedServers: [Server]) {
        removeKnownHosts(for: removedServers)
        removedServers.forEach { dependencies.didDeleteServerLocalData($0.id) }
    }

    func clearAmbiguousCloudRecoveryIfNeeded() throws {
        if stateStore.ambiguousCloudRecovery != nil {
            try stateStore.clearAmbiguousCloudRecovery()
        }
    }

    private func failLoad(
        _ error: Error,
        operationID: UUID,
        generation: LoadGeneration
    ) async {
        guard !Task.isCancelled, acceptsLoad(generation) else { return }
        logger.error("Failed to load from CloudKit: \(error.localizedDescription)")
        logger.info(
            "Using local data: \(self.stateStore.workspaces.count) workspaces and \(self.stateStore.servers.count) servers"
        )

        if dependencies.remoteRepository.isAvailable && dependencies.isRemoteSchemaError(error) {
            logger.info("Schema error detected, attempting to initialize schema...")
            await initializeRemoteSchema(generation: generation)
        }
        guard !Task.isCancelled, acceptsLoad(generation) else { return }
        activeLoad = nil
        stateStore.failLoading(
            operationID: operationID,
            message: error.localizedDescription
        )
    }

    private func finishCancelledLoad(
        operationID: UUID,
        generation: LoadGeneration
    ) {
        guard activeLoad?.generation === generation else { return }
        activeLoad = nil
        stateStore.finishLoading(operationID: operationID)
    }

    private func finishActiveLoad(
        operationID: UUID,
        generation: LoadGeneration
    ) {
        guard acceptsLoad(generation) else { return }
        activeLoad = nil
        stateStore.finishLoading(operationID: operationID)
    }

    private func backfillMissingLocalRecordsIfNeeded(
        for changes: ServerRemoteChanges,
        generation: LoadGeneration
    ) async throws -> FullFetchBackfillResult? {
        guard !Task.isCancelled, acceptsLoad(generation) else { return nil }
        guard changes.isFullFetch, dependencies.remoteRepository.isAvailable else {
            return FullFetchBackfillResult(changes: changes, canReplaceLocalState: true)
        }

        let cloudWorkspaceIDs = Set(changes.workspaces.map(\.id))
        let cloudServerIDs = Set(changes.servers.map(\.id))
        let pendingMutations = try dependencies.syncRepository.pendingServerMutations()
        let missingCandidates = ServerStateStore.backfillCandidates(
            pendingMutations: pendingMutations,
            cloudWorkspaceIDs: cloudWorkspaceIDs,
            cloudServerIDs: cloudServerIDs,
            deletedWorkspaceIDs: Set(changes.deletedWorkspaceIDs),
            deletedServerIDs: Set(changes.deletedServerIDs)
        )
        let missingWorkspaces = missingCandidates.workspaces
        let missingServers = missingCandidates.servers

        guard !missingWorkspaces.isEmpty || !missingServers.isEmpty else {
            return FullFetchBackfillResult(changes: changes, canReplaceLocalState: true)
        }

        logger.warning(
            "CloudKit full fetch is missing \(missingWorkspaces.count) pending workspaces and \(missingServers.count) pending servers; attempting explicit pending-upsert recovery"
        )

        var uploadedWorkspaces: [Workspace] = []
        for workspace in missingWorkspaces {
            guard !Task.isCancelled, acceptsLoad(generation) else { return nil }
            do {
                try await dependencies.remoteRepository.saveWorkspace(workspace)
                guard !Task.isCancelled, acceptsLoad(generation) else { return nil }
                uploadedWorkspaces.append(workspace)
            } catch is CancellationError {
                return nil
            } catch {
                guard acceptsLoad(generation) else { return nil }
                logger.warning(
                    "Failed to backfill workspace \(workspace.name): \(error.localizedDescription)"
                )
            }
        }

        var knownWorkspaceIDs = cloudWorkspaceIDs
        knownWorkspaceIDs.formUnion(uploadedWorkspaces.map(\.id))

        var uploadedServers: [Server] = []
        for server in missingServers {
            guard !Task.isCancelled, acceptsLoad(generation) else { return nil }
            guard knownWorkspaceIDs.contains(server.workspaceId) else {
                logger.warning(
                    "Skipping server backfill for \(server.name) because workspace \(server.workspaceId) is unavailable in CloudKit"
                )
                continue
            }

            do {
                try await dependencies.remoteRepository.saveServer(server)
                guard !Task.isCancelled, acceptsLoad(generation) else { return nil }
                uploadedServers.append(server)
            } catch is CancellationError {
                return nil
            } catch {
                guard acceptsLoad(generation) else { return nil }
                logger.warning(
                    "Failed to backfill server \(server.name): \(error.localizedDescription)"
                )
            }
        }

        let backfillCompleted = uploadedWorkspaces.count == missingWorkspaces.count
            && uploadedServers.count == missingServers.count

        return FullFetchBackfillResult(
            changes: ServerRemoteChanges(
                servers: changes.servers + uploadedServers,
                workspaces: changes.workspaces + uploadedWorkspaces,
                deletedServerIDs: changes.deletedServerIDs,
                deletedWorkspaceIDs: changes.deletedWorkspaceIDs,
                isFullFetch: changes.isFullFetch,
                checkpoint: changes.checkpoint
            ),
            canReplaceLocalState: backfillCompleted
        )
    }
}
