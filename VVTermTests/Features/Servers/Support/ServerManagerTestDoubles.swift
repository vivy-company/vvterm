import Foundation
import Testing
@testable import VVTerm

@MainActor
final class ServerCancellationIgnoringGate<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?
    private(set) var isStarted = false
    private(set) var cancellationCount = 0

    func wait() async -> Value {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                isStarted = true
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancellationCount += 1
            }
        }
    }

    func resolve(_ value: Value) {
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(returning: value)
    }

    func waitUntilStarted() async -> Bool {
        for _ in 0..<2_000 {
            if isStarted { return true }
            await Task.yield()
        }
        return isStarted
    }

    func waitUntilCancelled() async -> Bool {
        for _ in 0..<2_000 {
            if cancellationCount > 0 { return true }
            await Task.yield()
        }
        return cancellationCount > 0
    }
}

@MainActor
final class ServerLocalRepositoryFake: ServerLocalRepository {
    var servers: [Server]
    var workspaces: [Workspace]
    var persistError: Error?
    var serverMutationJournalStoreError: Error?
    var serverMutationJournalClearError: Error?
    var serverMutationJournal: ServerDataMutationJournal?
    var ambiguousCloudRecoveryBackup: AmbiguousCloudRecoveryBackup?

    init(servers: [Server], workspaces: [Workspace]) {
        self.servers = servers
        self.workspaces = workspaces
    }

    func loadSnapshot() -> ServerLocalRepositorySnapshot {
        if let journal = serverMutationJournal {
            return ServerLocalRepositorySnapshot(
                servers: .loaded(
                    journal.presentsResultingState
                        ? journal.plan.resultingServers
                        : journal.plan.previousServers
                ),
                workspaces: .loaded(
                    journal.presentsResultingState
                        ? journal.plan.resultingWorkspaces
                        : journal.plan.previousWorkspaces
                )
            )
        }
        return ServerLocalRepositorySnapshot(
            servers: .loaded(servers),
            workspaces: .loaded(workspaces)
        )
    }

    func persist(servers: [Server], workspaces: [Workspace]) throws {
        if serverMutationJournal != nil { throw ServerLocalStoreError.serverDataMutationPending }
        if let persistError { throw persistError }
        self.servers = servers
        self.workspaces = workspaces
    }

    var replacementBackup: ServerCloudReplacementBackup?
    var replacementBackupError: Error?

    func replaceFromCloud(
        _ replacement: AmbiguousCloudRecoveryBackup,
        backingUp backup: ServerCloudReplacementBackup,
        commit: () throws -> Void
    ) throws {
        if let replacementBackupError { throw replacementBackupError }
        if let persistError { throw persistError }
        if backup.journal != nil, let serverMutationJournalClearError { throw serverMutationJournalClearError }
        try commit()
        replacementBackup = backup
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
        if let serverMutationJournalStoreError { throw serverMutationJournalStoreError }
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
        if let serverMutationJournalClearError { throw serverMutationJournalClearError }
        serverMutationJournal = nil
    }

}

@MainActor
final class ServerRemoteRepositoryFake: ServerRemoteRepository {
    var isAvailable: Bool
    var fetchHandler: (@MainActor (Bool, Int) async throws -> ServerRemoteChanges)?
    var saveServerHandler: (@MainActor (Server) async throws -> Void)?
    var saveWorkspaceHandler: (@MainActor (Workspace) async throws -> Void)?
    var createWorkspaceIfAbsentHandler: (@MainActor (Workspace) async throws -> Workspace)?
    var acceptError: Error?
    private(set) var fetchCount = 0
    private(set) var fetchForceFullModes: [Bool] = []
    private(set) var savedServers: [Server] = []
    private(set) var savedWorkspaces: [Workspace] = []
    private(set) var initialWorkspaceCandidates: [Workspace] = []
    private(set) var acceptedCheckpoints: [ServerRemoteChangeCheckpoint] = []

    init(isAvailable: Bool = false) {
        self.isAvailable = isAvailable
    }

    func fetchServerChanges(forceFullFetch: Bool) async throws -> ServerRemoteChanges {
        fetchCount += 1
        fetchForceFullModes.append(forceFullFetch)
        if let fetchHandler {
            return try await fetchHandler(forceFullFetch, fetchCount)
        }
        return ServerRemoteChanges(
            servers: [],
            workspaces: [],
            deletedServerIDs: [],
            deletedWorkspaceIDs: [],
            isFullFetch: forceFullFetch,
            checkpoint: ServerRemoteChangeCheckpoint(
                id: UUID(uuidString: "80000000-0000-0000-0000-000000000005")!
            )
        )
    }

    func fetchReplacementSnapshot() async throws -> ServerRemoteChanges {
        try await fetchServerChanges(forceFullFetch: true)
    }

    func acceptServerChanges(_ checkpoint: ServerRemoteChangeCheckpoint) throws {
        if let acceptError { throw acceptError }
        acceptedCheckpoints.append(checkpoint)
    }

    func saveServer(_ server: Server) async throws {
        savedServers.append(server)
        try await saveServerHandler?(server)
    }

    func saveWorkspace(_ workspace: Workspace) async throws {
        savedWorkspaces.append(workspace)
        try await saveWorkspaceHandler?(workspace)
    }

    func createWorkspaceIfAbsent(_ workspace: Workspace) async throws -> Workspace {
        initialWorkspaceCandidates.append(workspace)
        if let createWorkspaceIfAbsentHandler {
            return try await createWorkspaceIfAbsentHandler(workspace)
        }
        return workspace
    }
}

@MainActor
final class ServerSyncRepositoryFake: ServerSyncRepository {
    var enqueuedServerUpserts: [Server] = []
    var enqueuedServerMutations: [ServerPendingMutation] = []
    private(set) var drainCount = 0
    private(set) var completedDrainCount = 0
    var drainHandler: (@MainActor () async -> Void)?
    var enqueueError: Error?
    var clearError: Error?
    private(set) var clearCount = 0
    var environmentDeletionMutations: [ServerPendingMutation] = []

    func pendingServerMutations() -> [ServerPendingMutation] { enqueuedServerMutations }
    func clearPendingServerAndWorkspaceMutations(accept: () throws -> Void) throws {
        clearCount += 1
        if let clearError { throw clearError }
        try accept()
        enqueuedServerMutations.removeAll()
    }
    func removePendingServerMutation(_ mutationID: UUID) {
        enqueuedServerMutations.removeAll { $0.id == mutationID }
    }
    func enqueueServerUpsert(_ server: Server) throws {
        if let enqueueError { throw enqueueError }
        enqueuedServerUpserts.append(server)
    }
    func enqueueServerDelete(_ server: Server) throws {
        if let enqueueError { throw enqueueError }
    }
    func enqueueServerDataMutations(_ mutations: [ServerPendingMutation]) throws {
        if let enqueueError { throw enqueueError }
        var updated = enqueuedServerMutations
        for mutation in mutations {
            updated.removeAll {
                $0.payload.coalescingIdentity == mutation.payload.coalescingIdentity
            }
            updated.append(mutation)
        }
        enqueuedServerMutations = updated
    }
    func enqueueWorkspaceUpsert(_ workspace: Workspace) throws {
        if let enqueueError { throw enqueueError }
    }
    func enqueueWorkspaceDelete(_ workspace: Workspace) throws {
        if let enqueueError { throw enqueueError }
    }
    func drainPendingMutations() async {
        drainCount += 1
        await drainHandler?()
        completedDrainCount += 1
    }
}

enum ServerSyncRepositoryTestError: Error {
    case rejected
}

@MainActor
final class ServerManagerCredentialRepositoryFake:
    ServerManagerCredentialRepository,
    ServerCredentialTransactionRepository {
    var values: [UUID: ServerCredentials] = [:]
    var storedServers: [Server] = []
    var storedPasswords: [String?] = []
    var deletedServerIDs: [UUID] = []
    var preparedTransactions: [UUID: (Server?, Server, ServerCredentials)] = [:]
    var committedTransactionIDs: [UUID] = []
    var discardedTransactionIDs: [UUID] = []
    var prepareError: Error?
    var commitError: Error?
    var deleteError: Error?

    func prepareServerCredentialTransaction(
        id: UUID,
        previousServer: Server?,
        server: Server,
        credentials: ServerCredentials
    ) throws {
        if let prepareError { throw prepareError }
        preparedTransactions[id] = (previousServer, server, credentials)
    }

    func commitServerCredentialTransaction(
        id: UUID,
        previousServer: Server?,
        server: Server
    ) throws {
        if let commitError { throw commitError }
        guard let prepared = preparedTransactions[id] else {
            throw MissingStagedServerCredentials()
        }
        committedTransactionIDs.append(id)
        try storeCredentials(prepared.2, for: server)
    }

    func discardServerCredentialTransaction(id: UUID) throws {
        discardedTransactionIDs.append(id)
        preparedTransactions[id] = nil
    }

    func storeCredentials(_ credentials: ServerCredentials, for server: Server) throws {
        storedServers.append(server)
        storedPasswords.append(credentials.password)
        values[server.id] = credentials
    }

    func getCredentials(for server: Server) throws -> ServerCredentials {
        values[server.id] ?? ServerCredentials(serverId: server.id)
    }

    func deleteCredentials(for serverId: UUID) throws {
        if let deleteError { throw deleteError }
        deletedServerIDs.append(serverId)
        values[serverId] = nil
    }

    func cleanupCredentials(for server: Server) throws {
        try deleteCredentials(for: server.id)
    }
}

private extension ServerPendingMutation.Payload {
    var coalescingIdentity: String {
        switch self {
        case .serverUpsert(let server), .serverDelete(let server):
            return "server:\(server.id.uuidString)"
        case .initialWorkspaceCreate(let workspace),
             .workspaceUpsert(let workspace),
             .workspaceDelete(let workspace):
            return "workspace:\(workspace.id.uuidString)"
        }
    }
}

@MainActor
final class ProtectedServerActionAuthorizerFake: ProtectedServerActionAuthorizing {
    func authorize(
        _ server: Server,
        for action: ServerProtectedAction
    ) async -> Bool {
        true
    }
}

@MainActor
final class ServerKnownHostRepositoryFake: ServerKnownHostRepository {
    func remove(host: String, port: Int) {}
}

@MainActor
final class ServerManagerPreferencesFake: ServerManagerPreferences {
    var hasResolvedInitialWorkspace = true
    var hasSeenWelcome = true
    var freePlanGeneration: FreePlanGeneration? = .currentOneServer
}

enum TestTransactionError: Error {
    case persistence
}

enum ServerRemoteTestError: Error {
    case schema
}
