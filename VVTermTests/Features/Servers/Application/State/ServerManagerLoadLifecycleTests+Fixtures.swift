import Foundation
import Testing
@testable import VVTerm

extension ServerManagerLoadLifecycleTests {
    func makeManager(
        local: ServerLocalRepositoryFake? = nil,
        remote: ServerRemoteRepositoryFake,
        sync: ServerSyncRepositoryFake,
        preferences: ServerManagerPreferencesFake? = nil,
        isSyncEnabled: @escaping () -> Bool,
        isRemoteSchemaError: @escaping (Error) -> Bool = { _ in false },
        startsAutomatically: Bool = false,
        didDeleteServerLocalData: @escaping (UUID) -> Void = { _ in }
    ) -> ServerManager {
        ServerManager(
            dependencies: makeDependencies(
                local: local,
                remote: remote,
                sync: sync,
                preferences: preferences,
                isSyncEnabled: isSyncEnabled,
                isRemoteSchemaError: isRemoteSchemaError,
                didDeleteServerLocalData: didDeleteServerLocalData
            ),
            startsAutomatically: startsAutomatically
        )
    }

    func makeAmbiguousEmptyFetchFixture(
        didDeleteServerLocalData: @escaping (UUID) -> Void = { _ in }
    ) -> (
        manager: ServerManager,
        local: ServerLocalRepositoryFake,
        remote: ServerRemoteRepositoryFake,
        sync: ServerSyncRepositoryFake,
        workspace: Workspace,
        server: Server,
        checkpoint: ServerRemoteChangeCheckpoint
    ) {
        let workspace = makeWorkspace(name: "Local")
        let server = makeServer(workspaceID: workspace.id)
        let local = ServerLocalRepositoryFake(servers: [server], workspaces: [workspace])
        let checkpoint = ServerRemoteChangeCheckpoint(id: UUID())
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in
            ServerRemoteChanges(
                servers: [],
                workspaces: [],
                deletedServerIDs: [],
                deletedWorkspaceIDs: [],
                isFullFetch: true,
                checkpoint: checkpoint
            )
        }
        let sync = ServerSyncRepositoryFake()
        let manager = makeManager(
            local: local,
            remote: remote,
            sync: sync,
            isSyncEnabled: { true },
            didDeleteServerLocalData: didDeleteServerLocalData
        )
        return (manager, local, remote, sync, workspace, server, checkpoint)
    }

    func makeRemoteSyncCoordinator(
        local: ServerLocalRepositoryFake? = nil,
        remote: ServerRemoteRepositoryFake,
        sync: ServerSyncRepositoryFake,
        isSyncEnabled: @escaping () -> Bool,
        isRemoteSchemaError: @escaping (Error) -> Bool = { _ in false }
    ) -> ServerRemoteSyncCoordinator {
        makeDependencies(
            local: local,
            remote: remote,
            sync: sync,
            isSyncEnabled: isSyncEnabled,
            isRemoteSchemaError: isRemoteSchemaError
        ).remoteSyncCoordinator
    }

    func makeDependencies(
        local: ServerLocalRepositoryFake?,
        remote: ServerRemoteRepositoryFake,
        sync: ServerSyncRepositoryFake,
        preferences: ServerManagerPreferencesFake? = nil,
        isSyncEnabled: @escaping () -> Bool,
        isRemoteSchemaError: @escaping (Error) -> Bool,
        didDeleteServerLocalData: @escaping (UUID) -> Void = { _ in }
    ) -> ServerManagerDependencies {
        let now = { Date(timeIntervalSinceReferenceDate: 20_000) }
        let makeID = { UUID(uuidString: "90000000-0000-0000-0000-000000000002")! }
        let stateStore = ServerStateStore(
            dependencies: ServerStateStoreDependencies(
                localRepository: local ?? ServerLocalRepositoryFake(servers: [], workspaces: []),
                preferences: preferences ?? ServerManagerPreferencesFake(),
                isSyncEnabled: isSyncEnabled,
                now: now,
                makeID: makeID,
                defaultWorkspaceName: { "My Servers" }
            )
        )
        return ServerManagerDependencies(
            stateStore: stateStore,
            remoteRepository: remote,
            syncRepository: sync,
            credentialRepository: ServerManagerCredentialRepositoryFake(),
            actionAuthorizer: ProtectedServerActionAuthorizerFake(),
            knownHosts: ServerKnownHostRepositoryFake(),
            didDeleteServerLocalData: didDeleteServerLocalData,
            isRemoteSchemaError: isRemoteSchemaError,
            now: now,
            makeID: makeID
        )
    }

    @Test
    func queuePersistenceFailureIsReturnedWithoutStartingDrain() async {
        let workspace = makeWorkspace(name: "Local")
        let sync = ServerSyncRepositoryFake()
        sync.enqueueError = ServerSyncRepositoryTestError.rejected
        let manager = makeManager(
            local: ServerLocalRepositoryFake(servers: [], workspaces: [workspace]),
            remote: ServerRemoteRepositoryFake(),
            sync: sync,
            isSyncEnabled: { true }
        )
        let server = makeServer(workspaceID: workspace.id)

        await #expect(throws: VVTermError.self) {
            try await manager.apply(
                .create(server),
                credentials: ServerCredentials(serverId: server.id)
            )
        }

        #expect(sync.drainCount == 0)
    }

    func makeWorkspace(name: String) -> Workspace {
        Workspace(
            id: UUID(uuidString: "10000000-0000-0000-0000-000000000010")!,
            name: name,
            order: 0,
            createdAt: .distantPast,
            updatedAt: .distantPast
        )
    }

    func makeServer(
        id: UUID = UUID(uuidString: "20000000-0000-0000-0000-000000000010")!,
        workspaceID: UUID
    ) -> Server {
        Server(
            id: id,
            workspaceId: workspaceID,
            name: "Server",
            host: "server.example.test",
            username: "root",
            createdAt: .distantPast,
            updatedAt: .distantPast
        )
    }

    func makeRemoteChanges(
        workspaceName: String,
        workspaceID: UUID = UUID(),
        checkpoint: ServerRemoteChangeCheckpoint = ServerRemoteChangeCheckpoint(
            id: UUID(uuidString: "80000000-0000-0000-0000-000000000004")!
        )
    ) -> ServerRemoteChanges {
        ServerRemoteChanges(
            servers: [],
            workspaces: [
                Workspace(
                    id: workspaceID,
                    name: workspaceName,
                    order: 0,
                    createdAt: .distantPast,
                    updatedAt: .distantPast
                )
            ],
            deletedServerIDs: [],
            deletedWorkspaceIDs: [],
            isFullFetch: true,
            checkpoint: checkpoint
        )
    }

    func makePendingDeletionLocal() throws -> ServerLocalRepositoryFake {
        let workspace = Workspace(
            name: "Pending Deletion",
            order: 0,
            createdAt: .distantPast,
            updatedAt: .distantPast
        )
        let plan = try #require(WorkspaceDeletionPlan(
            workspaceID: workspace.id,
            servers: [],
            workspaces: [workspace],
            id: UUID(),
            mutationIDs: [UUID()],
            mutationDate: .distantPast
        ))
        let local = ServerLocalRepositoryFake(servers: [], workspaces: [workspace])
        local.serverMutationJournal = ServerDataMutationJournal(
            plan: ServerDataMutationPlan(workspaceDeletion: plan)
        )
        return local
    }
}
