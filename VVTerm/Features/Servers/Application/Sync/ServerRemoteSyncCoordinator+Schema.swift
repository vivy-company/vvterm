import Foundation
import os.log

extension ServerRemoteSyncCoordinator {
    func initializeRemoteSchema(generation: LoadGeneration) async {
        logger.info("Attempting to initialize CloudKit schema by pushing local data...")

        for workspace in stateStore.workspaces {
            guard !Task.isCancelled, acceptsLoad(generation) else { return }
            do {
                try await dependencies.remoteRepository.saveWorkspace(workspace)
                guard !Task.isCancelled, acceptsLoad(generation) else { return }
                logger.info("Pushed workspace to CloudKit: \(workspace.name)")
            } catch is CancellationError {
                return
            } catch {
                guard acceptsLoad(generation) else { return }
                logger.error(
                    "Failed to push workspace \(workspace.name): \(error.localizedDescription)"
                )
            }
        }

        for server in stateStore.servers {
            guard !Task.isCancelled, acceptsLoad(generation) else { return }
            do {
                try await dependencies.remoteRepository.saveServer(server)
                guard !Task.isCancelled, acceptsLoad(generation) else { return }
                logger.info("Pushed server to CloudKit: \(server.name)")
            } catch is CancellationError {
                return
            } catch {
                guard acceptsLoad(generation) else { return }
                logger.error(
                    "Failed to push server \(server.name): \(error.localizedDescription)"
                )
            }
        }

        logger.info("CloudKit schema initialization complete")
    }

    func resolveInitialWorkspaceIfNeeded(
        after changes: ServerRemoteChanges,
        generation: LoadGeneration
    ) async throws {
        guard changes.isFullFetch,
              changes.workspaces.isEmpty,
              changes.servers.isEmpty else {
            return
        }

        let pendingMutations = try dependencies.syncRepository.pendingServerMutations()
        let pendingCreate = pendingMutations.first { mutation in
            if case .initialWorkspaceCreate = mutation.payload {
                return true
            }
            return false
        }

        let candidate: Workspace
        let mutationID: UUID
        if let pendingCreate,
           case .initialWorkspaceCreate(let pendingWorkspace) = pendingCreate.payload {
            candidate = pendingWorkspace
            mutationID = pendingCreate.id
        } else {
            guard let workspace = stateStore.initialWorkspaceAfterAuthoritativeEmptyRemoteState(
                changes
            ) else {
                return
            }

            let previousServers = stateStore.servers
            let previousWorkspaces = stateStore.workspaces
            let result = try stateStore.planMutation(
                .insertWorkspace(workspace),
                now: dependencies.now()
            )
            guard case .workspaceUpsert(let savedWorkspace) = result.effect else {
                preconditionFailure("An initial workspace insert must produce a workspace upsert")
            }
            let pendingMutation = ServerPendingMutation(
                id: dependencies.makeID(),
                payload: .initialWorkspaceCreate(savedWorkspace),
                createdAt: dependencies.now()
            )
            let plan = ServerDataMutationPlan(
                id: dependencies.makeID(),
                kind: .workspaceUpsert(savedWorkspace.id),
                previousServers: previousServers,
                previousWorkspaces: previousWorkspaces,
                resultingServers: result.servers,
                resultingWorkspaces: result.workspaces,
                pendingMutations: [pendingMutation]
            )
            let journal = try serverDataMutationTransaction.commit(plan)
            if journal.presentsResultingState {
                stateStore.applyCommittedServerDataMutation(plan)
            }
            try stateStore.requireCompletedMutation(journal)
            candidate = savedWorkspace
            mutationID = pendingMutation.id
        }

        guard !Task.isCancelled, acceptsLoad(generation) else { return }
        let resolvedWorkspace = try await dependencies.remoteRepository.createWorkspaceIfAbsent(
            candidate
        )
        guard !Task.isCancelled, acceptsLoad(generation) else { return }
        try dependencies.syncRepository.removePendingServerMutation(mutationID)
        stateStore.replaceWorkspaceIfUnchanged(candidate, with: resolvedWorkspace)
        logger.info("Resolved the initial workspace after an authoritative empty CloudKit fetch")
    }

    func applyPendingSyncOverlay() throws {
        stateStore.applyPendingSyncOverlay(
            try dependencies.syncRepository.pendingServerMutations()
        )
    }

    func reconcilePendingServerAndWorkspaceUpsertsAgainstRemote(
        _ changes: ServerRemoteChanges
    ) throws {
        let snapshot = try dependencies.syncRepository.pendingServerMutations()
        let fetchedServersByID = Dictionary(
            uniqueKeysWithValues: changes.servers.map { ($0.id, $0) }
        )
        let fetchedWorkspacesByID = Dictionary(
            uniqueKeysWithValues: changes.workspaces.map { ($0.id, $0) }
        )

        for mutation in snapshot {
            switch mutation.payload {
            case .serverUpsert(let pendingServer):
                guard let fetchedServer = fetchedServersByID[pendingServer.id],
                      fetchedServer.updatedAt >= pendingServer.updatedAt else {
                    continue
                }
                try dependencies.syncRepository.removePendingServerMutation(mutation.id)
            case .workspaceUpsert(let pendingWorkspace):
                guard let fetchedWorkspace = fetchedWorkspacesByID[pendingWorkspace.id],
                      fetchedWorkspace.updatedAt >= pendingWorkspace.updatedAt else {
                    continue
                }
                try dependencies.syncRepository.removePendingServerMutation(mutation.id)
            case .initialWorkspaceCreate:
                guard changes.isFullFetch,
                      !changes.workspaces.isEmpty || !changes.servers.isEmpty else {
                    continue
                }
                try dependencies.syncRepository.removePendingServerMutation(mutation.id)
            case .serverDelete, .workspaceDelete:
                continue
            }
        }
    }

    private var serverDataMutationTransaction: ServerDataMutationTransaction {
        stateStore.makeServerDataMutationTransaction(
            mutationQueue: dependencies.syncRepository,
            credentials: dependencies.credentialRepository
        )
    }

    enum ServerDataMutationRecoveryResult: Equatable {
        case none
        case complete
        case pending
    }

    func recoverPendingServerDataMutation() -> ServerDataMutationRecoveryResult {
        do {
            guard let journal = try serverDataMutationTransaction.resumePending() else {
                stateStore.restorePersistedCollections()
                return .none
            }
            if journal.presentsResultingState {
                applyCommittedServerDataMutation(journal.plan)
            }
            guard journal.phase == .complete else {
                stateStore.offerCloudRecoveryIfNeeded()
                logger.error("Server data mutation recovery remains pending")
                return .pending
            }
            return .complete
        } catch {
            stateStore.offerCloudRecoveryIfNeeded()
            logger.error("Could not resume server data mutation: \(error.localizedDescription)")
            return .pending
        }
    }

    private func applyCommittedServerDataMutation(_ plan: ServerDataMutationPlan) {
        let deletedServerIDs = Set(plan.deletedServers.map(\.id))
        for server in plan.deletedServers {
            removeKnownHostIfUnused(for: server, excluding: deletedServerIDs)
        }
        stateStore.applyCommittedServerDataMutation(plan)
        plan.deletedServers.forEach {
            dependencies.didDeleteServerLocalData($0.id)
        }
    }

    func removeKnownHosts(for deletedServers: [Server]) {
        let deletedServerIDs = Set(deletedServers.map(\.id))
        for server in deletedServers {
            removeKnownHostIfUnused(for: server, excluding: deletedServerIDs)
        }
    }

    func repairOrphanedServers() throws {
        let repair = stateStore.repairOrphanedServers(at: dependencies.now())
        guard repair.workspace != nil || !repair.servers.isEmpty else { return }

        if stateStore.isSyncEnabled {
            let createdAt = dependencies.now()
            var mutations: [ServerPendingMutation] = []
            if let workspace = repair.workspace {
                mutations.append(
                    ServerPendingMutation(
                        id: dependencies.makeID(),
                        payload: .workspaceUpsert(workspace),
                        createdAt: createdAt
                    )
                )
                logger.warning(
                    "Created repair workspace '\(workspace.name)' to recover orphaned servers"
                )
            }
            mutations += repair.servers.enumerated().map { index, server in
                ServerPendingMutation(
                    id: dependencies.makeID(),
                    payload: .serverUpsert(server),
                    createdAt: createdAt.addingTimeInterval(TimeInterval(index + 1))
                )
            }
            try dependencies.syncRepository.enqueueServerDataMutations(mutations)
        }
        logger.warning("Repaired \(repair.servers.count) orphaned servers")
    }
}

enum AuthoritativeServerResyncError: LocalizedError {
    case remoteUnavailable
    case incompleteSnapshot

    var errorDescription: String? {
        switch self {
        case .remoteUnavailable:
            return "iCloud is not available for a full server data refresh."
        case .incompleteSnapshot:
            return "iCloud did not return a complete server data snapshot."
        }
    }
}
