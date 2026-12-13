import Foundation
import Combine
import os.log

@MainActor
struct ServerStateStoreDependencies {
    let localRepository: any ServerLocalRepository
    let preferences: any ServerManagerPreferences
    let isSyncEnabled: () -> Bool
    let now: () -> Date
    let makeID: () -> UUID
    let defaultWorkspaceName: () -> String
}

nonisolated enum ServerStateStoreError: Error, Equatable, Sendable {
    case proAccessRequiredForCustomEnvironment
}

@MainActor
final class ServerStateStore: ObservableObject {
    @Published var snapshot: ServerManagerSnapshot

    let dependencies: ServerStateStoreDependencies
    private let mutationCommands = ServerMutationCommandRepository()
    let logger = Logger(
        subsystem: "app.vivy.VVTerm",
        category: "ServerStateStore"
    )
    var initialWorkspaceBootstrapState = InitialWorkspaceBootstrapState.inactive

    init(dependencies: ServerStateStoreDependencies) {
        self.dependencies = dependencies
        snapshot = ServerManagerSnapshot(
            freePlanGeneration: dependencies.preferences.freePlanGeneration ?? .currentOneServer
        )
        loadLocalData()
        refreshFreePlanGeneration(persistCurrentIfNeeded: !isSyncEnabled)
    }

    var servers: [Server] { snapshot.servers }
    var workspaces: [Workspace] { snapshot.workspaces }
    var loadState: ServerDataLoadState { snapshot.loadState }
    var localStorageIssues: [ServerLocalStorageIssue] { snapshot.localStorageIssues }
    var ambiguousCloudRecovery: AmbiguousCloudRecoveryState? {
        snapshot.ambiguousCloudRecovery
    }
    var freePlanGeneration: FreePlanGeneration { snapshot.freePlanGeneration }
    var isLoading: Bool { loadState.isLoading }
    var error: String? { loadState.errorMessage }
    var isSyncEnabled: Bool { dependencies.isSyncEnabled() }
    var shouldForceRemoteFullFetchForBootstrap: Bool {
        initialWorkspaceBootstrapState == .awaitingAuthoritativeRemoteState
    }

    var hasPendingServerDataMutation: Bool {
        (try? dependencies.localRepository.loadServerDataMutationJournal()) != nil
    }

    var localCacheContainsUserData: Bool {
        !servers.isEmpty || !workspaces.isEmpty
    }

    var hasResolvedInitialWorkspace: Bool {
        get { dependencies.preferences.hasResolvedInitialWorkspace }
        set { dependencies.preferences.hasResolvedInitialWorkspace = newValue }
    }

    var hasSeenWelcome: Bool {
        dependencies.preferences.hasSeenWelcome
    }

    func startLoading(operationID: UUID) -> UUID {
        updateSnapshot { snapshot in
            _ = snapshot.loadState.start(operationID: operationID)
        }
        return operationID
    }

    @discardableResult
    func finishLoading(operationID: UUID) -> Bool {
        var didFinish = false
        updateSnapshot { snapshot in
            didFinish = snapshot.loadState.finish(operationID: operationID)
        }
        return didFinish
    }

    @discardableResult
    func failLoading(operationID: UUID, message: String) -> Bool {
        var didFail = false
        updateSnapshot { snapshot in
            didFail = snapshot.loadState.fail(operationID: operationID, message: message)
        }
        return didFail
    }

    func resetLoading() {
        updateSnapshot { $0.loadState.reset() }
    }

    func dismissLocalStorageIssues() {
        updateSnapshot { $0.localStorageIssues.removeAll() }
    }

    func automaticFullFetchNeedsRecovery(
        _ changes: ServerRemoteChanges,
        pendingMutations: [ServerPendingMutation]
    ) -> Bool {
        guard changes.isFullFetch, localCacheContainsUserData else {
            return false
        }

        let cloudServerIDs = Set(changes.servers.map(\.id))
        let cloudWorkspaceIDs = Set(changes.workspaces.map(\.id))
        let deletedServerIDs = Set(changes.deletedServerIDs)
        let deletedWorkspaceIDs = Set(changes.deletedWorkspaceIDs)
        var explainedServerIDs = cloudServerIDs.union(deletedServerIDs)
        var explainedWorkspaceIDs = cloudWorkspaceIDs.union(deletedWorkspaceIDs)
        if initialWorkspaceBootstrapState == .awaitingAuthoritativeRemoteState {
            explainedWorkspaceIDs.insert(InitialWorkspaceBootstrapState.workspaceID)
        }

        for mutation in pendingMutations {
            switch mutation.payload {
            case .serverUpsert(let server), .serverDelete(let server):
                explainedServerIDs.insert(server.id)
            case .initialWorkspaceCreate(let workspace),
                 .workspaceUpsert(let workspace),
                 .workspaceDelete(let workspace):
                explainedWorkspaceIDs.insert(workspace.id)
            }
        }

        let hasUnexplainedServer = servers.contains { server in
            !explainedServerIDs.contains(server.id)
                && !deletedWorkspaceIDs.contains(server.workspaceId)
        }
        let hasUnexplainedWorkspace = workspaces.contains {
            !explainedWorkspaceIDs.contains($0.id)
        }
        return hasUnexplainedServer || hasUnexplainedWorkspace
    }

    func preserveAmbiguousCloudRecoveryBackup() throws {
        let backup = AmbiguousCloudRecoveryBackup(
            servers: servers,
            workspaces: workspaces
        )
        try dependencies.localRepository.storeAmbiguousCloudRecoveryBackup(backup)
        let storedBackup = try dependencies.localRepository.loadAmbiguousCloudRecoveryBackup()
        guard storedBackup != nil else { throw ServerLocalStoreError.persistenceFailed }
        updateSnapshot { $0.ambiguousCloudRecovery = .decisionRequired }
    }

    func clearAmbiguousCloudRecovery() throws {
        try dependencies.localRepository.clearAmbiguousCloudRecoveryBackup()
        updateSnapshot { $0.ambiguousCloudRecovery = nil }
    }

    func persistCurrentCollections() {
        do {
            try persistCurrentCollectionsForRemoteAcceptance()
        } catch {
            logger.error("Failed to persist local server data: \(error.localizedDescription)")
        }
    }

    func persistCurrentCollectionsForRemoteAcceptance() throws {
        try dependencies.localRepository.persist(
            servers: servers,
            workspaces: workspaces
        )
    }

    func restorePersistedCollections() {
        applyPersistedCollections(dependencies.localRepository.loadSnapshot())
    }

    func clearLocalDataAndState() throws {
        try dependencies.localRepository.clearServerData()
        var nextSnapshot = snapshot
        nextSnapshot.servers = []
        nextSnapshot.workspaces = []
        nextSnapshot.loadState.reset()
        snapshot = nextSnapshot
    }

    func commitMutation(
        _ command: ServerMutationCommand,
        now: Date
    ) throws -> ServerMutationCommandResult {
        let result = try mutationCommands.execute(
            command,
            servers: servers,
            workspaces: workspaces,
            now: now
        )
        try dependencies.localRepository.persist(
            servers: result.servers,
            workspaces: result.workspaces
        )
        applyMutationResult(result)
        return result
    }

    func planMutation(
        _ command: ServerMutationCommand,
        now: Date
    ) throws -> ServerMutationCommandResult {
        try mutationCommands.execute(
            command,
            servers: servers,
            workspaces: workspaces,
            now: now
        )
    }

    func applyMutationResult(_ result: ServerMutationCommandResult) {
        replaceCollections(servers: result.servers, workspaces: result.workspaces)
    }

    func makeServerDataMutationTransaction(
        mutationQueue: any ServerDataMutationEnqueuing,
        credentials: any ServerMutationCredentialTransacting
    ) -> ServerDataMutationTransaction {
        ServerDataMutationTransaction(
            store: dependencies.localRepository,
            mutationQueue: mutationQueue,
            credentials: credentials
        )
    }

    func applyCommittedServerDataMutation(_ plan: ServerDataMutationPlan) {
        replaceCollections(
            servers: plan.resultingServers,
            workspaces: plan.resultingWorkspaces
        )
    }

    func replaceCollections(servers: [Server], workspaces: [Workspace]) {
        updateSnapshot { snapshot in
            snapshot.servers = servers
            snapshot.workspaces = workspaces
        }
    }

    func applyPendingSyncOverlay(_ mutations: [ServerPendingMutation]) {
        var updatedServers = servers
        var updatedWorkspaces = workspaces

        for mutation in mutations {
            let workspace: Workspace
            switch mutation.payload {
            case .initialWorkspaceCreate(let candidate), .workspaceUpsert(let candidate):
                workspace = candidate
            case .serverUpsert, .serverDelete, .workspaceDelete:
                continue
            }
            if let index = updatedWorkspaces.firstIndex(where: { $0.id == workspace.id }) {
                updatedWorkspaces[index] = workspace
            } else {
                updatedWorkspaces.append(workspace)
            }
        }

        for mutation in mutations {
            guard case .serverUpsert(let server) = mutation.payload else { continue }
            if let index = updatedServers.firstIndex(where: { $0.id == server.id }) {
                updatedServers[index] = server
            } else {
                updatedServers.append(server)
            }
        }

        for mutation in mutations {
            guard case .serverDelete(let server) = mutation.payload else { continue }
            updatedServers.removeAll { $0.id == server.id }
        }

        for mutation in mutations {
            guard case .workspaceDelete(let workspace) = mutation.payload else { continue }
            updatedWorkspaces.removeAll { $0.id == workspace.id }
            updatedServers.removeAll { $0.workspaceId == workspace.id }
        }

        replaceCollections(servers: updatedServers, workspaces: updatedWorkspaces)
    }

    @discardableResult
    func replaceWorkspaceIfUnchanged(
        _ expected: Workspace,
        with replacement: Workspace
    ) -> Bool {
        guard expected.id == replacement.id,
              let index = workspaces.firstIndex(where: { $0.id == expected.id }),
              workspaces[index] == expected else {
            return false
        }
        updateSnapshot { $0.workspaces[index] = replacement }
        return true
    }
}
