import Foundation
import Testing
@testable import VVTerm

@MainActor
final class ServerStateLocalRepository: ServerLocalRepository {
    var servers: [Server]
    var workspaces: [Workspace]
    var persistError: Error?
    var persistAttempts = 0
    var serverMutationJournal: ServerDataMutationJournal?
    var ambiguousCloudRecoveryBackup: AmbiguousCloudRecoveryBackup?

    private let serverLoadResult: ServerLocalLoadResult<[Server]>?
    private let workspaceLoadResult: ServerLocalLoadResult<[Workspace]>?

    init(servers: [Server], workspaces: [Workspace]) {
        self.servers = servers
        self.workspaces = workspaces
        serverLoadResult = nil
        workspaceLoadResult = nil
    }

    init(
        serverLoadResult: ServerLocalLoadResult<[Server]>,
        workspaceLoadResult: ServerLocalLoadResult<[Workspace]>
    ) {
        servers = []
        workspaces = []
        self.serverLoadResult = serverLoadResult
        self.workspaceLoadResult = workspaceLoadResult
    }

    func loadSnapshot() -> ServerLocalRepositorySnapshot {
        ServerLocalRepositorySnapshot(
            servers: serverLoadResult ?? .loaded(servers),
            workspaces: workspaceLoadResult ?? .loaded(workspaces)
        )
    }

    func persist(servers: [Server], workspaces: [Workspace]) throws {
        persistAttempts += 1
        if serverMutationJournal != nil { throw ServerLocalStoreError.serverDataMutationPending }
        if let persistError { throw persistError }
        self.servers = servers
        self.workspaces = workspaces
    }

    func replaceFromCloud(
        _ replacement: AmbiguousCloudRecoveryBackup,
        backingUp backup: ServerCloudReplacementBackup,
        commit: () throws -> Void
    ) throws {
        if let persistError { throw persistError }
        try commit()
        servers = replacement.servers
        workspaces = replacement.workspaces
        serverMutationJournal = nil
        ambiguousCloudRecoveryBackup = nil
    }

    func clearServerData() throws {
        if serverMutationJournal != nil { throw ServerLocalStoreError.serverDataMutationPending }
        servers = []
        workspaces = []
    }

    func loadAmbiguousCloudRecoveryBackup() throws -> AmbiguousCloudRecoveryBackup? {
        ambiguousCloudRecoveryBackup
    }
    func storeAmbiguousCloudRecoveryBackup(_ backup: AmbiguousCloudRecoveryBackup) throws {
        if ambiguousCloudRecoveryBackup == nil {
            ambiguousCloudRecoveryBackup = backup
        }
    }
    func clearAmbiguousCloudRecoveryBackup() throws {
        ambiguousCloudRecoveryBackup = nil
    }

    func loadServerDataMutationJournal() throws -> ServerDataMutationJournal? {
        serverMutationJournal
    }
    func storeServerDataMutationJournal(
        _ journal: ServerDataMutationJournal
    ) throws {
        serverMutationJournal = journal
    }
    func materializeServerDataMutation(_ plan: ServerDataMutationPlan) throws {
        if let persistError { throw persistError }
        servers = plan.resultingServers
        workspaces = plan.resultingWorkspaces
    }
    func restorePreviousCollections(_ plan: ServerDataMutationPlan) throws {
        if let persistError { throw persistError }
        servers = plan.previousServers
        workspaces = plan.previousWorkspaces
    }
    func clearServerDataMutationJournal() throws {
        serverMutationJournal = nil
    }

}

@MainActor
final class ServerStatePreferences: ServerManagerPreferences {
    var hasResolvedInitialWorkspace = true
    var hasSeenWelcome = true
    var freePlanGeneration: FreePlanGeneration? = .currentOneServer
}

enum ServerStateStoreTestError: Error {
    case persistence
}
