import Foundation
import Combine
import os.log

@MainActor
final class ServerManager: ObservableObject, ServerMutationRepository {
    let stateStore: ServerStateStore

    var servers: [Server] {
        stateStore.servers
    }

    var workspaces: [Workspace] {
        stateStore.workspaces
    }

    var freePlanGeneration: FreePlanGeneration {
        stateStore.freePlanGeneration
    }

    let dependencies: ServerManagerDependencies
    let logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "ServerManager")
    private var stateObservation: AnyCancellable?

    var remoteSyncCoordinator: ServerRemoteSyncCoordinator {
        dependencies.remoteSyncCoordinator
    }

    init(
        dependencies: ServerManagerDependencies,
        startsAutomatically: Bool = true
    ) {
        self.dependencies = dependencies
        stateStore = dependencies.stateStore
        stateObservation = stateStore.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        if startsAutomatically {
            remoteSyncCoordinator.startAutomaticLoad()
        }
    }

    // MARK: - Pending Remote Sync

    /// Clear all local data and re-download from CloudKit
    func clearLocalDataAndResync() async throws {
        try await remoteSyncCoordinator.clearLocalDataAndResync()
    }

    func resolveAmbiguousCloudRecovery(
        _ choice: AmbiguousCloudRecoveryChoice
    ) async throws {
        try await remoteSyncCoordinator.resolveAmbiguousCloudRecovery(choice)
    }

    // MARK: - Data Loading

    func loadData() async {
        await remoteSyncCoordinator.loadData()
    }

    func refreshCloudData() async {
        await remoteSyncCoordinator.refreshCloudData()
    }

    func handleSyncDisabled() {
        remoteSyncCoordinator.handleSyncDisabled()
    }

    // MARK: - Server CRUD

    func validate(_ mutation: ServerMutation, hasProAccess: Bool) throws {
        switch mutation {
        case .create:
            guard stateStore.canAddServer(hasProAccess: hasProAccess) else {
                throw VVTermError.proRequired(.unlimitedServers)
            }
        case .update(let server):
            guard stateStore.server(withID: server.id) != nil else {
                throw VVTermError.serverNotFound
            }
        }
    }

    func apply(
        _ mutation: ServerMutation,
        credentials: ServerCredentials
    ) async throws -> Server {
        let command: ServerMutationCommand
        switch mutation {
        case .create(let server):
            command = .insertServer(server)

        case .update(let server):
            command = .updateServer(server)
        }
        let previousServers = servers
        let previousWorkspaces = workspaces
        let result = try stateStore.planMutation(
            command,
            now: dependencies.now()
        )

        guard case .serverUpsert(let savedServer) = result.effect else {
            preconditionFailure("A server save command must produce a server upsert")
        }
        let previousServer: Server?
        switch mutation {
        case .create:
            previousServer = nil
        case .update:
            previousServer = previousServers.first { $0.id == savedServer.id }
        }
        let transactionID = dependencies.makeID()
        let plan = ServerDataMutationPlan(
            id: transactionID,
            previousServers: previousServers,
            previousWorkspaces: previousWorkspaces,
            resultingServers: result.servers,
            resultingWorkspaces: result.workspaces,
            pendingMutation: ServerPendingMutation(
                id: dependencies.makeID(),
                payload: .serverUpsert(savedServer),
                createdAt: dependencies.now()
            ),
            credentialAction: .replace(
                transactionID: transactionID,
                previousServer: previousServer,
                server: savedServer
            )
        )
        let journal = try serverDataMutationTransaction.commitSave(
            plan,
            credentials: credentials
        )
        if journal.presentsResultingState {
            stateStore.applyCommittedServerDataMutation(plan)
        }
        guard journal.phase == .complete else {
            throw VVTermError.serverDataMutationRecoveryPending
        }
        await remoteSyncCoordinator.drainPendingMutations()

        let action: String
        switch mutation {
        case .create:
            action = "Added"
        case .update:
            action = "Updated"
        }
        logger.info("\(action) server: \(savedServer.name)")
        return savedServer
    }

    func deleteServer(_ server: Server) async throws {
        guard let storedServer = servers.first(where: { $0.id == server.id }) else { return }
        guard await dependencies.actionAuthorizer.authorize(
            storedServer,
            for: .delete
        ) else {
            throw VVTermError.authorizationRequired
        }

        try await deleteServerData(storedServer)
    }

    private func deleteServerData(_ server: Server) async throws {
        let result = try stateStore.planMutation(
            .deleteServer(server.id),
            now: dependencies.now()
        )
        let plan = ServerDataMutationPlan(
            id: dependencies.makeID(),
            previousServers: servers,
            previousWorkspaces: workspaces,
            resultingServers: result.servers,
            resultingWorkspaces: result.workspaces,
            pendingMutation: ServerPendingMutation(
                id: dependencies.makeID(),
                payload: .serverDelete(server),
                createdAt: dependencies.now()
            ),
            credentialAction: .delete([server])
        )
        let journal = try serverDataMutationTransaction.commit(plan)
        applyCommittedServerDataMutation(journal)
        guard journal.phase == .complete else {
            throw VVTermError.serverDataMutationRecoveryPending
        }
        await remoteSyncCoordinator.drainPendingMutations()
        logger.info("Deleted server: \(server.name)")
    }

    var serverDataMutationTransaction: ServerDataMutationTransaction {
        stateStore.makeServerDataMutationTransaction(
            mutationQueue: dependencies.syncRepository,
            credentials: dependencies.credentialRepository
        )
    }

    func updateLastConnected(for server: Server) async throws {
        try stateStore.updateLastConnected(for: server.id, at: dependencies.now())
    }

    func publishDetectedSystemIdentity(
        _ identity: RemoteSystemIdentity,
        detectedFor connectedServer: Server
    ) async {
        guard var storedServer = servers.first(where: { $0.id == connectedServer.id }) else {
            return
        }
        guard ServerRemoteEndpoint(server: storedServer) == ServerRemoteEndpoint(server: connectedServer) else {
            logger.info("Ignored stale system detection for server: \(connectedServer.name)")
            return
        }
        guard storedServer.detectedSystemIdentity != identity else { return }

        let previousServers = servers
        let previousWorkspaces = workspaces
        storedServer.detectedSystemIdentity = identity
        do {
            let result = try stateStore.planMutation(
                .updateServer(storedServer),
                now: dependencies.now()
            )
            guard case .serverUpsert(let savedServer) = result.effect else {
                preconditionFailure("A detected system update must produce a server upsert")
            }
            let plan = ServerDataMutationPlan(
                id: dependencies.makeID(),
                kind: .serverSave(savedServer.id),
                previousServers: previousServers,
                previousWorkspaces: previousWorkspaces,
                resultingServers: result.servers,
                resultingWorkspaces: result.workspaces,
                pendingMutations: [
                    ServerPendingMutation(
                        id: dependencies.makeID(),
                        payload: .serverUpsert(savedServer),
                        createdAt: dependencies.now()
                    )
                ]
            )
            try commitServerDataMutation(plan)
            remoteSyncCoordinator.schedulePendingMutationDrain()
        } catch {
            logger.error("Failed to save detected system identity")
        }
    }
}
