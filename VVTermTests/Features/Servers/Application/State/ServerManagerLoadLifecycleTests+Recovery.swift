import Foundation
import Testing
@testable import VVTerm

extension ServerManagerLoadLifecycleTests {
    @Test(arguments: [AmbiguousCloudRecoveryChoice.replaceWithCloud, .keepLocal])
    func lostStagingAllowsExplicitRecoveryAndDeletion(_ choice: AmbiguousCloudRecoveryChoice) async throws {
        let fixture = makeAmbiguousEmptyFetchFixture()
        await fixture.manager.loadData()
        let credentials = try #require(
            fixture.manager.dependencies.credentialRepository as? ServerManagerCredentialRepositoryFake
        )
        credentials.commitError = KeychainError.itemNotFound
        var edited = fixture.server
        edited.name = "Uncommitted edit"
        await #expect(throws: VVTermError.self) {
            try await fixture.manager.apply(.update(edited), credentials: ServerCredentials(serverId: edited.id))
        }
        #expect(fixture.local.serverMutationJournal?.phase == .finalizingCredentials)
        let restarted = makeManager(
            local: fixture.local, remote: fixture.remote, sync: fixture.sync, isSyncEnabled: { true }
        )
        fixture.local.persistError = TestTransactionError.persistence
        #expect(restarted.remoteSyncCoordinator.recoverPendingServerDataMutation() == .pending)
        #expect(fixture.local.serverMutationJournal != nil)
        fixture.local.persistError = nil
        #expect(restarted.remoteSyncCoordinator.recoverPendingServerDataMutation() == .none)
        #expect(fixture.local.serverMutationJournal == nil)
        #expect(fixture.local.servers == [fixture.server])
        #expect(fixture.sync.enqueuedServerMutations.isEmpty)
        #expect(restarted.stateStore.ambiguousCloudRecovery == .decisionRequired)
        #expect(fixture.remote.fetchCount == 1)

        try await restarted.resolveAmbiguousCloudRecovery(choice)
        #expect(fixture.remote.fetchForceFullModes == [false, true])
        #expect(restarted.stateStore.ambiguousCloudRecovery == nil)
        if choice == .keepLocal {
            #expect(restarted.servers == [fixture.server])
            try await restarted.deleteServer(fixture.server)
        }
        #expect(restarted.servers.isEmpty)
    }

    @Test
    func automaticEmptyFullFetchPreservesLocalDataAndCheckpoint() async {
        let workspace = makeWorkspace(name: "Local after account change")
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
            isSyncEnabled: { true }
        )

        await manager.loadData()

        #expect(manager.servers == [server])
        #expect(manager.workspaces == [workspace])
        #expect(local.servers == [server])
        #expect(local.workspaces == [workspace])
        #expect(local.ambiguousCloudRecoveryBackup?.servers == [server])
        #expect(local.ambiguousCloudRecoveryBackup?.workspaces == [workspace])
        #expect(manager.stateStore.ambiguousCloudRecovery != nil)
        #expect(remote.acceptedCheckpoints.isEmpty)
        #expect(sync.drainCount == 0)

        let restartedManager = makeManager(
            local: local,
            remote: remote,
            sync: sync,
            isSyncEnabled: { true }
        )
        #expect(restartedManager.stateStore.ambiguousCloudRecovery != nil)
    }

    @Test
    func durableRecoveryDecisionBlocksAutomaticFetchAfterRestart() async throws {
        let workspace = makeWorkspace(name: "Local")
        let server = makeServer(workspaceID: workspace.id)
        let local = ServerLocalRepositoryFake(servers: [server], workspaces: [workspace])
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in
            ServerRemoteChanges(
                servers: [],
                workspaces: [],
                deletedServerIDs: [],
                deletedWorkspaceIDs: [],
                isFullFetch: true,
                checkpoint: ServerRemoteChangeCheckpoint(id: UUID())
            )
        }
        let sync = ServerSyncRepositoryFake()
        let firstManager = makeManager(
            local: local,
            remote: remote,
            sync: sync,
            isSyncEnabled: { true }
        )

        await firstManager.loadData()
        #expect(remote.fetchCount == 1)

        let unrelatedWorkspace = Workspace(
            id: UUID(uuidString: "10000000-0000-0000-0000-000000000099")!,
            name: "Other Account",
            order: 0,
            createdAt: .distantPast,
            updatedAt: .distantPast
        )
        remote.fetchHandler = { _, _ in
            ServerRemoteChanges(
                servers: [],
                workspaces: [unrelatedWorkspace],
                deletedServerIDs: [],
                deletedWorkspaceIDs: [],
                isFullFetch: true,
                checkpoint: ServerRemoteChangeCheckpoint(id: UUID())
            )
        }
        let restartedManager = makeManager(
            local: local,
            remote: remote,
            sync: sync,
            isSyncEnabled: { true }
        )

        await restartedManager.loadData()

        #expect(remote.fetchCount == 1)
        #expect(restartedManager.servers == [server])
        #expect(restartedManager.workspaces == [workspace])
        #expect(local.ambiguousCloudRecoveryBackup != nil)
        #expect(remote.acceptedCheckpoints.isEmpty)

        try await restartedManager.resolveAmbiguousCloudRecovery(.replaceWithCloud)

        #expect(remote.fetchCount == 2)
        #expect(remote.fetchForceFullModes == [false, true])
        #expect(restartedManager.servers.isEmpty)
        #expect(restartedManager.workspaces == [unrelatedWorkspace])
        #expect(local.ambiguousCloudRecoveryBackup == nil)
    }

    @Test
    func nonEmptyFullFetchWithUnexplainedMissingLocalIDsRequiresDecision() async {
        let localWorkspace = makeWorkspace(name: "Local")
        let localServer = makeServer(workspaceID: localWorkspace.id)
        let cloudWorkspace = Workspace(
            id: UUID(uuidString: "10000000-0000-0000-0000-000000000099")!,
            name: "Cloud",
            order: 0,
            createdAt: .distantPast,
            updatedAt: .distantPast
        )
        let cloudServer = Server(
            id: UUID(uuidString: "20000000-0000-0000-0000-000000000099")!,
            workspaceId: cloudWorkspace.id,
            name: "Cloud Server",
            host: "cloud.example.test",
            username: "root",
            createdAt: .distantPast,
            updatedAt: .distantPast
        )
        let local = ServerLocalRepositoryFake(
            servers: [localServer],
            workspaces: [localWorkspace]
        )
        let checkpoint = ServerRemoteChangeCheckpoint(id: UUID())
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in
            ServerRemoteChanges(
                servers: [cloudServer],
                workspaces: [cloudWorkspace],
                deletedServerIDs: [],
                deletedWorkspaceIDs: [],
                isFullFetch: true,
                checkpoint: checkpoint
            )
        }
        let manager = makeManager(
            local: local,
            remote: remote,
            sync: ServerSyncRepositoryFake(),
            isSyncEnabled: { true }
        )

        await manager.loadData()

        #expect(manager.servers == [localServer])
        #expect(manager.workspaces == [localWorkspace])
        #expect(local.ambiguousCloudRecoveryBackup?.servers == [localServer])
        #expect(local.ambiguousCloudRecoveryBackup?.workspaces == [localWorkspace])
        #expect(manager.stateStore.ambiguousCloudRecovery != nil)
        #expect(remote.acceptedCheckpoints.isEmpty)
    }

    @Test
    func emptyFullFetchWithCompleteDeletionEvidenceCanReplaceLocalData() async {
        let workspace = makeWorkspace(name: "Deleted remotely")
        let server = makeServer(workspaceID: workspace.id)
        let local = ServerLocalRepositoryFake(servers: [server], workspaces: [workspace])
        let checkpoint = ServerRemoteChangeCheckpoint(id: UUID())
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in
            ServerRemoteChanges(
                servers: [],
                workspaces: [],
                deletedServerIDs: [server.id],
                deletedWorkspaceIDs: [workspace.id],
                isFullFetch: true,
                checkpoint: checkpoint
            )
        }
        var deletedLocalDataIDs: [UUID] = []
        let manager = makeManager(
            local: local,
            remote: remote,
            sync: ServerSyncRepositoryFake(),
            isSyncEnabled: { true },
            didDeleteServerLocalData: { deletedLocalDataIDs.append($0) }
        )

        await manager.loadData()

        #expect(manager.servers.isEmpty)
        #expect(manager.workspaces.isEmpty)
        #expect(local.ambiguousCloudRecoveryBackup == nil)
        #expect(manager.stateStore.ambiguousCloudRecovery == nil)
        #expect(remote.acceptedCheckpoints == [checkpoint])
        #expect(deletedLocalDataIDs == [server.id])
    }

    @Test
    func durableRemoteDeletionCleansLocalDataWhenCheckpointAcceptanceFails() async {
        let workspace = makeWorkspace(name: "Deleted remotely")
        let server = makeServer(workspaceID: workspace.id)
        let local = ServerLocalRepositoryFake(servers: [server], workspaces: [workspace])
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.acceptError = ServerRemoteTestError.schema
        remote.fetchHandler = { _, _ in
            ServerRemoteChanges(
                servers: [],
                workspaces: [],
                deletedServerIDs: [server.id],
                deletedWorkspaceIDs: [workspace.id],
                isFullFetch: true,
                checkpoint: ServerRemoteChangeCheckpoint(id: UUID())
            )
        }
        var deletedLocalDataIDs: [UUID] = []
        let manager = makeManager(
            local: local,
            remote: remote,
            sync: ServerSyncRepositoryFake(),
            isSyncEnabled: { true },
            didDeleteServerLocalData: { deletedLocalDataIDs.append($0) }
        )

        await manager.loadData()

        #expect(local.servers.isEmpty)
        #expect(manager.servers.isEmpty)
        #expect(remote.acceptedCheckpoints.isEmpty)
        #expect(deletedLocalDataIDs == [server.id])
    }

    @Test
    func ambiguousEmptyFetchCanKeepLocalData() async throws {
        let fixture = makeAmbiguousEmptyFetchFixture()

        await fixture.manager.loadData()
        try await fixture.manager.resolveAmbiguousCloudRecovery(.keepLocal)

        #expect(fixture.manager.servers == [fixture.server])
        #expect(fixture.manager.workspaces == [fixture.workspace])
        #expect(fixture.remote.savedServers.isEmpty)
        #expect(fixture.remote.savedWorkspaces.isEmpty)
        #expect(fixture.remote.acceptedCheckpoints == [fixture.checkpoint])
        #expect(fixture.remote.fetchForceFullModes == [false, true])
        #expect(fixture.local.ambiguousCloudRecoveryBackup == nil)
        #expect(fixture.manager.stateStore.ambiguousCloudRecovery == nil)
    }

    @Test
    func ambiguousEmptyFetchCanUploadLocalData() async throws {
        let fixture = makeAmbiguousEmptyFetchFixture()

        await fixture.manager.loadData()
        try await fixture.manager.resolveAmbiguousCloudRecovery(.uploadLocal)

        #expect(fixture.remote.savedWorkspaces == [fixture.workspace])
        #expect(fixture.remote.savedServers == [fixture.server])
        #expect(fixture.remote.acceptedCheckpoints == [fixture.checkpoint])
        #expect(fixture.local.ambiguousCloudRecoveryBackup == nil)
        #expect(fixture.manager.stateStore.ambiguousCloudRecovery == nil)
    }

    @Test
    func failedAmbiguousUploadKeepsLocalBackupAndCheckpointPending() async {
        let fixture = makeAmbiguousEmptyFetchFixture()
        fixture.remote.saveWorkspaceHandler = { _ in
            throw ServerRemoteTestError.schema
        }

        await fixture.manager.loadData()
        await #expect(throws: ServerRemoteTestError.self) {
            try await fixture.manager.resolveAmbiguousCloudRecovery(.uploadLocal)
        }

        #expect(fixture.manager.servers == [fixture.server])
        #expect(fixture.manager.workspaces == [fixture.workspace])
        #expect(fixture.local.ambiguousCloudRecoveryBackup != nil)
        #expect(fixture.manager.stateStore.ambiguousCloudRecovery != nil)
        #expect(fixture.remote.acceptedCheckpoints.isEmpty)
    }

    @Test
    func ambiguousEmptyFetchCanReplaceLocalDataAfterExplicitChoice() async throws {
        var deletedLocalDataIDs: [UUID] = []
        let fixture = makeAmbiguousEmptyFetchFixture {
            deletedLocalDataIDs.append($0)
        }

        await fixture.manager.loadData()
        try await fixture.manager.resolveAmbiguousCloudRecovery(.replaceWithCloud)

        #expect(fixture.manager.servers.isEmpty)
        #expect(fixture.manager.workspaces.isEmpty)
        #expect(fixture.local.servers.isEmpty)
        #expect(fixture.local.workspaces.isEmpty)
        #expect(fixture.sync.clearCount == 1)
        #expect(fixture.remote.acceptedCheckpoints == [fixture.checkpoint])
        #expect(fixture.remote.fetchForceFullModes == [false, true])
        #expect(fixture.local.ambiguousCloudRecoveryBackup == nil)
        #expect(fixture.manager.stateStore.ambiguousCloudRecovery == nil)
        #expect(deletedLocalDataIDs == [fixture.server.id])
    }

    @Test
    func fullFetchRemoteDeletionDoesNotBackfillStaleLocalServer() async {
        let workspace = makeWorkspace(name: "Workspace")
        let staleServer = makeServer(workspaceID: workspace.id)
        let local = ServerLocalRepositoryFake(
            servers: [staleServer],
            workspaces: [workspace]
        )
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in
            ServerRemoteChanges(
                servers: [],
                workspaces: [workspace],
                deletedServerIDs: [staleServer.id],
                deletedWorkspaceIDs: [],
                isFullFetch: true,
                checkpoint: ServerRemoteChangeCheckpoint(id: UUID())
            )
        }
        let manager = makeManager(
            local: local,
            remote: remote,
            sync: ServerSyncRepositoryFake(),
            isSyncEnabled: { true }
        )

        await manager.loadData()

        #expect(manager.servers.isEmpty)
        #expect(remote.savedServers.isEmpty)
    }
}
