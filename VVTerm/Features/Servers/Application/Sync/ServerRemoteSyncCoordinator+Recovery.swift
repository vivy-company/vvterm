import Foundation
import os.log

extension ServerRemoteSyncCoordinator {
    func clearLocalDataAndResync() async throws {
        if let activeLoad { await activeLoad.task.value }
        // A routine refresh cannot override an unfinished edit.
        try stateStore.requireNoPendingServerDataMutation()
        try await recover(.replaceWithCloud)
    }

    func resolveAmbiguousCloudRecovery(_ choice: AmbiguousCloudRecoveryChoice) async throws {
        if let activeLoad { await activeLoad.task.value }
        guard stateStore.ambiguousCloudRecovery != nil else { return }
        if choice != .replaceWithCloud {
            try stateStore.requireNoPendingServerDataMutation()
        }
        try await recover(choice)
    }

    private func recover(_ choice: AmbiguousCloudRecoveryChoice) async throws {
        try Task.checkCancellation()
        guard activeRecovery == nil else { throw ServerDataMutationTransactionError.recoveryPending }
        guard stateStore.isSyncEnabled, dependencies.remoteRepository.isAvailable else {
            throw AmbiguousCloudRecoveryError.remoteUnavailable
        }
        let operation = LoadGeneration()
        activeRecovery = operation
        defer {
            if activeRecovery === operation { activeRecovery = nil }
        }

        let before = try replacementBackup()
        let changes: ServerRemoteChanges
        if choice == .replaceWithCloud {
            changes = try await dependencies.remoteRepository.fetchReplacementSnapshot()
        } else {
            changes = try await dependencies.remoteRepository.fetchServerChanges(forceFullFetch: true)
        }
        try checkRecovery(operation)
        guard changes.isFullFetch else { throw AmbiguousCloudRecoveryError.incompleteSnapshot }
        // Edits made while the fetch was suspended were never part of the user's decision.
        guard try replacementBackup() == before else {
            throw ServerDataMutationTransactionError.recoveryPending
        }

        switch choice {
        case .replaceWithCloud:
            try replaceWithCloud(changes, backingUp: before)
        case .keepLocal, .uploadLocal:
            try stateStore.persistCurrentCollectionsForRemoteAcceptance()
            if choice == .uploadLocal {
                for workspace in before.local.workspaces {
                    try await dependencies.remoteRepository.saveWorkspace(workspace)
                    try checkRecovery(operation)
                }
                for server in before.local.servers {
                    try await dependencies.remoteRepository.saveServer(server)
                    try checkRecovery(operation)
                }
                guard try replacementBackup() == before else {
                    throw ServerDataMutationTransactionError.recoveryPending
                }
            }
            try dependencies.remoteRepository.acceptServerChanges(changes.checkpoint)
            try clearAmbiguousCloudRecoveryIfNeeded()
        }
        stateStore.resetLoading()
        stateStore.refreshFreePlanGeneration(persistCurrentIfNeeded: true)
        if choice == .uploadLocal { await drainPendingMutations() }
    }

    private func checkRecovery(_ operation: LoadGeneration) throws {
        try Task.checkCancellation()
        guard activeRecovery === operation, stateStore.isSyncEnabled, dependencies.remoteRepository.isAvailable else {
            throw AmbiguousCloudRecoveryError.remoteUnavailable
        }
    }

    private func replacementBackup() throws -> ServerCloudReplacementBackup {
        let store = stateStore.dependencies.localRepository
        return ServerCloudReplacementBackup(
            local: AmbiguousCloudRecoveryBackup(servers: stateStore.servers, workspaces: stateStore.workspaces),
            journal: try store.loadServerDataMutationJournal(),
            pending: try dependencies.syncRepository.pendingServerMutations(),
            original: try store.loadAmbiguousCloudRecoveryBackup()
        )
    }

    private func replaceWithCloud(
        _ changes: ServerRemoteChanges,
        backingUp backup: ServerCloudReplacementBackup
    ) throws {
        let workspaceIDs = Set(changes.workspaces.map(\.id))
        let serverIDs = Set(changes.servers.map(\.id))
        guard workspaceIDs.count == changes.workspaces.count, serverIDs.count == changes.servers.count,
              workspaceIDs.isDisjoint(with: changes.deletedWorkspaceIDs),
              serverIDs.isDisjoint(with: changes.deletedServerIDs),
              changes.servers.allSatisfy({ workspaceIDs.contains($0.workspaceId) }) else {
            throw AmbiguousCloudRecoveryError.incompleteSnapshot
        }

        let replacement = AmbiguousCloudRecoveryBackup(
            servers: stateStore.dedupedServers(from: changes.servers),
            workspaces: stateStore.dedupedWorkspaces(from: changes.workspaces)
        )
        try stateStore.dependencies.localRepository.replaceFromCloud(replacement, backingUp: backup) {
            try dependencies.syncRepository.clearPendingServerAndWorkspaceMutations {
                try dependencies.remoteRepository.acceptServerChanges(changes.checkpoint)
            }
        }
        stateStore.updateSnapshot {
            $0.servers = replacement.servers
            $0.workspaces = replacement.workspaces
            $0.ambiguousCloudRecovery = nil
        }
        // Never commit or delete live credentials while discarding a superseded save.
        if let journal = backup.journal, !journal.didCleanCredentialStaging,
           case .replace(let id, _, _) = journal.plan.credentialAction {
            do {
                try dependencies.credentialRepository.discardServerCredentialTransaction(id: id)
            } catch {
                logger.error("Could not remove temporary credentials after cloud replacement")
            }
        }
        cleanLocalData(for: serversRemovedFrom(backup.local.servers))
    }
}
