import Foundation
import Testing
@testable import VVTerm

extension ServerManagerMutationTransactionTests {
    @Test
    func pendingServerSaveBlocksLastConnectedAndAuthoritativeResync() async throws {
        let workspace = makeWorkspace()
        let server = makeServer(workspaceID: workspace.id)
        let local = ServerLocalRepositoryFake(servers: [server], workspaces: [workspace])
        let credentials = ServerManagerCredentialRepositoryFake()
        credentials.commitError = TestTransactionError.persistence
        let sync = ServerSyncRepositoryFake()
        let manager = makeManager(local: local, credentials: credentials, sync: sync)

        await #expect(throws: VVTermError.self) {
            try await manager.apply(
                .update(server),
                credentials: ServerCredentials(serverId: server.id)
            )
        }
        await #expect(throws: ServerDataMutationTransactionError.self) {
            try await manager.updateLastConnected(for: server)
        }
        await #expect(throws: ServerDataMutationTransactionError.self) {
            try await manager.clearLocalDataAndResync()
        }

        #expect(manager.servers.first?.lastConnected == nil)
        #expect(local.servers.first?.lastConnected == nil)
        #expect(sync.clearCount == 0)
    }

    @Test
    func workspaceUpsertQueueFailureKeepsDurableLocalStateAndSyncIntent() async throws {
        let workspace = makeWorkspace()
        let local = ServerLocalRepositoryFake(servers: [], workspaces: [workspace])
        let credentials = ServerManagerCredentialRepositoryFake()
        let sync = ServerSyncRepositoryFake()
        sync.enqueueError = ServerSyncRepositoryTestError.rejected
        let manager = makeManager(local: local, credentials: credentials, sync: sync)
        var editedWorkspace = workspace
        editedWorkspace.name = "Changed"

        await #expect(throws: VVTermError.self) {
            try await manager.updateWorkspace(editedWorkspace)
        }

        #expect(manager.workspaces.map(\.name) == ["Changed"])
        #expect(local.workspaces.map(\.name) == ["Changed"])
        #expect(local.serverMutationJournal?.phase == .enqueueing)
        #expect(sync.enqueuedServerMutations.isEmpty)

        sync.enqueueError = nil
        let recovered = try #require(
            try manager.stateStore.makeServerDataMutationTransaction(
                mutationQueue: sync,
                credentials: credentials
            ).resumePending()
        )

        #expect(recovered.phase == .complete)
        #expect(sync.enqueuedServerMutations.count == 1)
        guard case .workspaceUpsert(let queuedWorkspace) = sync.enqueuedServerMutations[0].payload else {
            Issue.record("Expected a workspace upsert")
            return
        }
        #expect(queuedWorkspace.name == "Changed")
    }

    @Test
    func workspaceReorderQueueFailureNeverCommitsOnlyPartOfTheBatch() async throws {
        let first = makeWorkspace()
        let second = Workspace(
            id: UUID(uuidString: "10000000-0000-0000-0000-000000000002")!,
            name: "Second",
            order: 1,
            createdAt: .distantPast,
            updatedAt: .distantPast
        )
        let local = ServerLocalRepositoryFake(servers: [], workspaces: [first, second])
        let credentials = ServerManagerCredentialRepositoryFake()
        let sync = ServerSyncRepositoryFake()
        sync.enqueueError = ServerSyncRepositoryTestError.rejected
        let manager = makeManager(local: local, credentials: credentials, sync: sync)

        await #expect(throws: VVTermError.self) {
            try await manager.reorderWorkspaces(from: IndexSet(integer: 0), to: 2)
        }

        #expect(manager.workspaces.map(\.id) == [second.id, first.id])
        #expect(local.workspaces.map(\.id) == [second.id, first.id])
        #expect(local.serverMutationJournal?.plan.pendingMutations.count == 2)
        #expect(sync.enqueuedServerMutations.isEmpty)

        sync.enqueueError = nil
        let recovered = try #require(
            try manager.stateStore.makeServerDataMutationTransaction(
                mutationQueue: sync,
                credentials: credentials
            ).resumePending()
        )

        #expect(recovered.phase == .complete)
        #expect(sync.enqueuedServerMutations.count == 2)
    }

    @Test
    func pendingWorkspaceMutationBlocksOtherMutationsAndAuthoritativeResync() async throws {
        let first = makeWorkspace()
        let second = Workspace(
            id: UUID(uuidString: "10000000-0000-0000-0000-000000000002")!,
            name: "Second",
            order: 1,
            createdAt: .distantPast,
            updatedAt: .distantPast
        )
        let custom = ServerEnvironment(
            id: UUID(uuidString: "30000000-0000-0000-0000-000000000001")!,
            name: "Review",
            shortName: "Rev",
            colorHex: "#123456"
        )
        var workspaceWithEnvironment = second
        workspaceWithEnvironment.environments.append(custom)
        let local = ServerLocalRepositoryFake(
            servers: [],
            workspaces: [first, workspaceWithEnvironment]
        )
        let credentials = ServerManagerCredentialRepositoryFake()
        let sync = ServerSyncRepositoryFake()
        sync.enqueueError = ServerSyncRepositoryTestError.rejected
        let manager = makeManager(local: local, credentials: credentials, sync: sync)
        var editedFirst = first
        editedFirst.name = "Pending"

        await #expect(throws: VVTermError.self) {
            try await manager.updateWorkspace(editedFirst)
        }
        await #expect(throws: ServerDataMutationTransactionError.self) {
            try await manager.deleteWorkspace(workspaceWithEnvironment)
        }
        await #expect(throws: ServerDataMutationTransactionError.self) {
            _ = try await manager.deleteEnvironment(custom, in: workspaceWithEnvironment)
        }
        await #expect(throws: ServerDataMutationTransactionError.self) {
            try await manager.clearLocalDataAndResync()
        }

        #expect(local.serverMutationJournal?.plan.kind == .workspaceUpsert(first.id))
        #expect(local.workspaces.map(\.id) == [first.id, second.id])
        #expect(sync.clearCount == 0)
    }

    func makeManager(
        local: ServerLocalRepositoryFake,
        credentials: ServerManagerCredentialRepositoryFake,
        sync: ServerSyncRepositoryFake,
        didDeleteServerLocalData: @escaping (UUID) -> Void = { _ in }
    ) -> ServerManager {
        let now = { Date(timeIntervalSinceReferenceDate: 10_000) }
        var ids = (1...20).map {
            UUID(uuidString: String(format: "90000000-0000-0000-0000-%012d", $0))!
        }
        let makeID = { ids.removeFirst() }
        let stateStore = ServerStateStore(
            dependencies: ServerStateStoreDependencies(
                localRepository: local,
                preferences: ServerManagerPreferencesFake(),
                isSyncEnabled: { false },
                now: now,
                makeID: makeID,
                defaultWorkspaceName: { "My Servers" }
            )
        )
        return ServerManager(
            dependencies: ServerManagerDependencies(
                stateStore: stateStore,
                remoteRepository: ServerRemoteRepositoryFake(),
                syncRepository: sync,
                credentialRepository: credentials,
                actionAuthorizer: ProtectedServerActionAuthorizerFake(),
                knownHosts: ServerKnownHostRepositoryFake(),
                didDeleteServerLocalData: didDeleteServerLocalData,
                isRemoteSchemaError: { _ in false },
                now: now,
                makeID: makeID
            ),
            startsAutomatically: false
        )
    }

    func makeWorkspace() -> Workspace {
        Workspace(
            id: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!,
            name: "Workspace",
            order: 0,
            createdAt: .distantPast,
            updatedAt: .distantPast
        )
    }

    func makeServer(
        workspaceID: UUID,
        id: UUID = UUID(uuidString: "20000000-0000-0000-0000-000000000001")!,
        name: String = "Server",
        host: String = "server.example.test"
    ) -> Server {
        Server(
            id: id,
            workspaceId: workspaceID,
            name: name,
            host: host,
            username: "root",
            createdAt: .distantPast,
            updatedAt: .distantPast
        )
    }
}
