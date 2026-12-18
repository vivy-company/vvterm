import Foundation
import Combine
import os.log

extension ServerStateStore {
    func createCustomEnvironment(
        name: String,
        color: String,
        hasProAccess: Bool
    ) throws -> ServerEnvironment {
        guard hasProAccess else {
            throw ServerStateStoreError.proAccessRequiredForCustomEnvironment
        }
        return ServerEnvironment(
            id: dependencies.makeID(),
            name: name,
            shortName: String(name.prefix(4)),
            colorHex: color,
            isBuiltIn: false
        )
    }

    static func backfillCandidates(
        pendingMutations: [ServerPendingMutation],
        cloudWorkspaceIDs: Set<UUID>,
        cloudServerIDs: Set<UUID>,
        deletedWorkspaceIDs: Set<UUID>,
        deletedServerIDs: Set<UUID>
    ) -> (workspaces: [Workspace], servers: [Server]) {
        var pendingWorkspacesByID: [UUID: Workspace] = [:]
        var pendingServersByID: [UUID: Server] = [:]
        for mutation in pendingMutations {
            switch mutation.payload {
            case .workspaceUpsert(let workspace):
                pendingWorkspacesByID[workspace.id] = workspace
            case .serverUpsert(let server):
                pendingServersByID[server.id] = server
            case .initialWorkspaceCreate, .workspaceDelete, .serverDelete:
                continue
            }
        }

        let missingWorkspaces = pendingWorkspacesByID.values.filter {
            !cloudWorkspaceIDs.contains($0.id)
                && !deletedWorkspaceIDs.contains($0.id)
        }
        let missingWorkspaceIDs = Set(missingWorkspaces.map(\.id))
        let missingServers = pendingServersByID.values.filter {
            !cloudServerIDs.contains($0.id)
                && !deletedServerIDs.contains($0.id)
                && !deletedWorkspaceIDs.contains($0.workspaceId)
                && (cloudWorkspaceIDs.contains($0.workspaceId)
                    || missingWorkspaceIDs.contains($0.workspaceId))
        }
        return (
            missingWorkspaces.sorted { $0.id.uuidString < $1.id.uuidString },
            missingServers.sorted { $0.id.uuidString < $1.id.uuidString }
        )
    }

    static func workspaceForOrphanRepair(
        existingWorkspaces: [Workspace],
        servers: [Server],
        fallbackWorkspace: Workspace
    ) -> Workspace? {
        let workspaceIDs = Set(existingWorkspaces.map(\.id))
        guard servers.contains(where: { !workspaceIDs.contains($0.workspaceId) }) else {
            return nil
        }
        return existingWorkspaces.first ?? fallbackWorkspace
    }

    var freeTierPolicy: ServerFreeTierPolicy {
        ServerFreeTierPolicy(generation: freePlanGeneration)
    }

    func movePolicy(hasProAccess: Bool) -> ServerMovePolicy {
        ServerMovePolicy(
            workspaces: workspaces,
            unlockedWorkspaceIDs: unlockedWorkspaceIDs(hasProAccess: hasProAccess),
            hasProAccess: hasProAccess
        )
    }

    func loadLocalData() {
        let persisted = dependencies.localRepository.loadSnapshot()
        applyPersistedCollections(persisted)
        let pendingJournal = try? dependencies.localRepository.loadServerDataMutationJournal()
        if (try? dependencies.localRepository.loadAmbiguousCloudRecoveryBackup()) != nil {
            updateSnapshot { $0.ambiguousCloudRecovery = .decisionRequired }
        }
        let containsInitialWorkspace = workspaces.contains {
            $0.id == InitialWorkspaceBootstrapState.workspaceID
        } || pendingJournal?.plan.resultingWorkspaces.contains {
            $0.id == InitialWorkspaceBootstrapState.workspaceID
        } == true
        initialWorkspaceBootstrapState = InitialWorkspaceBootstrapState.initial(
            hasResolvedInitialWorkspace: hasResolvedInitialWorkspace,
            hasSeenWelcome: hasSeenWelcome,
            hasLocalWorkspaces: !workspaces.isEmpty,
            hasInitialWorkspace: containsInitialWorkspace,
            hasPendingMutation: pendingJournal != nil
        )
        if !isSyncEnabled {
            createInitialWorkspaceForLocalUseIfNeeded()
        }
    }

    func offerCloudRecoveryIfNeeded() {
        guard isSyncEnabled, hasPendingServerDataMutation, ambiguousCloudRecovery == nil else { return }
        updateSnapshot { $0.ambiguousCloudRecovery = .decisionRequired }
    }

    func requireCompletedMutation(_ journal: ServerDataMutationJournal) throws {
        guard journal.phase == .complete else {
            offerCloudRecoveryIfNeeded()
            throw VVTermError.serverDataMutationRecoveryPending
        }
    }

    func requireNoPendingServerDataMutation() throws {
        guard !hasPendingServerDataMutation else {
            throw ServerDataMutationTransactionError.recoveryPending
        }
    }

    func applyPersistedCollections(_ persisted: ServerLocalRepositorySnapshot) {
        var nextSnapshot = snapshot

        switch persisted.servers {
        case .missing:
            nextSnapshot.servers = []
        case .loaded(let servers):
            nextSnapshot.servers = servers
        case .unreadable(let issue):
            nextSnapshot.servers = []
            appendLocalStorageIssue(issue, to: &nextSnapshot)
        }

        switch persisted.workspaces {
        case .missing:
            nextSnapshot.workspaces = []
        case .loaded(let workspaces):
            nextSnapshot.workspaces = workspaces
        case .unreadable(let issue):
            nextSnapshot.workspaces = []
            appendLocalStorageIssue(issue, to: &nextSnapshot)
        }

        snapshot = nextSnapshot
    }

    private func appendLocalStorageIssue(
        _ issue: ServerLocalStorageIssue,
        to snapshot: inout ServerManagerSnapshot
    ) {
        guard !snapshot.localStorageIssues.contains(where: { $0.id == issue.id }) else {
            return
        }
        snapshot.localStorageIssues.append(issue)
        logger.error("Quarantined unreadable local \(issue.collection.rawValue, privacy: .public) data")
    }

    func persistFreePlanGeneration(_ generation: FreePlanGeneration) {
        updateSnapshot { $0.freePlanGeneration = generation }
        dependencies.preferences.freePlanGeneration = generation
    }

    func makeDefaultWorkspace(id: UUID) -> Workspace {
        let date = dependencies.now()
        return Workspace(
            id: id,
            name: dependencies.defaultWorkspaceName(),
            colorHex: "#007AFF",
            order: 0,
            createdAt: date,
            updatedAt: date
        )
    }

    func resolveInitialWorkspaceBootstrap() {
        hasResolvedInitialWorkspace = true
        initialWorkspaceBootstrapState = .inactive
    }

    func dedupedWorkspaces(from workspaces: [Workspace]) -> [Workspace] {
        var byID: [UUID: Workspace] = [:]
        for workspace in workspaces {
            byID[workspace.id] = workspace
        }
        return Array(byID.values).sorted { $0.order < $1.order }
    }

    func dedupedServers(from servers: [Server]) -> [Server] {
        var byID: [UUID: Server] = [:]
        for server in servers {
            byID[server.id] = server
        }
        return Array(byID.values).sorted { $0.name < $1.name }
    }

    func updateSnapshot(_ update: (inout ServerManagerSnapshot) -> Void) {
        var nextSnapshot = snapshot
        update(&nextSnapshot)
        snapshot = nextSnapshot
    }
}
