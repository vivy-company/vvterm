import Foundation
import Testing
@testable import VVTerm

@Suite(.serialized)
@MainActor
struct ServerManagerLoadLifecycleTests {
    @Test
    func syncDisableCancelsLoadAndRejectsCancellationIgnoringCompletion() async {
        var syncEnabled = true
        let gate = ServerCancellationIgnoringGate<ServerRemoteChanges>()
        let remote = ServerRemoteRepositoryFake()
        remote.fetchHandler = { _, _ in await gate.wait() }
        let sync = ServerSyncRepositoryFake()
        let manager = makeManager(
            remote: remote,
            sync: sync,
            isSyncEnabled: { syncEnabled }
        )
        let loadTask = Task { await manager.loadData() }

        #expect(await gate.waitUntilStarted())
        syncEnabled = false
        manager.handleSyncDisabled()

        #expect(await gate.waitUntilCancelled())
        let checkpoint = ServerRemoteChangeCheckpoint(
            id: UUID(uuidString: "80000000-0000-0000-0000-000000000001")!
        )
        gate.resolve(
            makeRemoteChanges(
                workspaceName: "Late Remote",
                checkpoint: checkpoint
            )
        )
        await loadTask.value

        #expect(manager.workspaces.isEmpty)
        #expect(manager.servers.isEmpty)
        #expect(manager.stateStore.loadState.phase == .idle)
        #expect(sync.drainCount == 0)
        #expect(remote.acceptedCheckpoints.isEmpty)
    }

    @Test
    func notificationRefreshReadsAgainAfterAnOlderLoadCompletes() async {
        let gate = ServerCancellationIgnoringGate<ServerRemoteChanges>()
        let remote = ServerRemoteRepositoryFake()
        let firstChanges = makeRemoteChanges(workspaceName: "Before notification")
        let latestChanges = makeRemoteChanges(
            workspaceName: "After notification",
            workspaceID: firstChanges.workspaces[0].id
        )
        remote.fetchHandler = { _, call in
            if call == 1 { return await gate.wait() }
            return latestChanges
        }
        let manager = makeManager(remote: remote, sync: ServerSyncRepositoryFake(), isSyncEnabled: { true })
        let load = Task { await manager.loadData() }
        #expect(await gate.waitUntilStarted())
        var refreshStarted = false
        let refresh = Task {
            refreshStarted = true
            await manager.refreshCloudData()
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !refreshStarted, ContinuousClock.now < deadline { await Task.yield() }
        #expect(refreshStarted)
        gate.resolve(firstChanges)
        await load.value
        await refresh.value
        #expect(remote.fetchCount == 2)
        #expect(manager.workspaces.map(\.name) == ["After notification"])
    }

    @Test
    func restartAcceptsCheckpointOnlyAfterRemoteBatchPersists() async {
        let local = ServerLocalRepositoryFake(servers: [], workspaces: [])
        local.persistError = TestTransactionError.persistence
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        let checkpoint = ServerRemoteChangeCheckpoint(
            id: UUID(uuidString: "80000000-0000-0000-0000-000000000002")!
        )
        let changes = makeRemoteChanges(
            workspaceName: "Durable Remote",
            checkpoint: checkpoint
        )
        remote.fetchHandler = { _, _ in changes }
        let sync = ServerSyncRepositoryFake()
        let firstManager = makeManager(
            local: local,
            remote: remote,
            sync: sync,
            isSyncEnabled: { true }
        )

        await firstManager.loadData()

        #expect(remote.acceptedCheckpoints.isEmpty)
        #expect(local.workspaces.isEmpty)
        #expect(firstManager.workspaces.isEmpty)
        #expect(sync.drainCount == 0)

        local.persistError = nil
        let restartedManager = makeManager(
            local: local,
            remote: remote,
            sync: sync,
            isSyncEnabled: { true }
        )
        await restartedManager.loadData()

        #expect(remote.fetchCount == 2)
        #expect(remote.acceptedCheckpoints == [checkpoint])
        #expect(local.workspaces.map(\.name) == ["Durable Remote"])
        #expect(sync.drainCount == 1)
    }

    @Test
    func clearAndResyncForcesFullReplacementWithoutClearingFirst() async throws {
        let oldWorkspace = makeWorkspace(name: "Old Local")
        let oldServer = makeServer(workspaceID: oldWorkspace.id)
        let remoteWorkspace = makeWorkspace(name: "Remote")
        let remoteServer = makeServer(
            id: UUID(uuidString: "20000000-0000-0000-0000-000000000011")!,
            workspaceID: remoteWorkspace.id
        )
        let local = ServerLocalRepositoryFake(
            servers: [oldServer],
            workspaces: [oldWorkspace]
        )
        let checkpoint = ServerRemoteChangeCheckpoint(id: UUID())
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { forceFullFetch, _ in
            #expect(forceFullFetch)
            return ServerRemoteChanges(
                servers: [remoteServer],
                workspaces: [remoteWorkspace],
                deletedServerIDs: [],
                deletedWorkspaceIDs: [],
                isFullFetch: true,
                checkpoint: checkpoint
            )
        }
        let sync = ServerSyncRepositoryFake()
        var deletedLocalDataIDs: [UUID] = []
        let manager = makeManager(
            local: local,
            remote: remote,
            sync: sync,
            isSyncEnabled: { true },
            didDeleteServerLocalData: { deletedLocalDataIDs.append($0) }
        )

        try await manager.clearLocalDataAndResync()

        #expect(manager.workspaces == [remoteWorkspace])
        #expect(manager.servers == [remoteServer])
        #expect(local.workspaces == [remoteWorkspace])
        #expect(local.servers == [remoteServer])
        #expect(remote.acceptedCheckpoints == [checkpoint])
        #expect(sync.clearCount == 1)
        #expect(deletedLocalDataIDs == [oldServer.id])
    }

    @Test
    func clearAndResyncCanExplicitlyAcceptAnEmptyCloudSnapshot() async throws {
        let workspace = makeWorkspace(name: "Local")
        let server = makeServer(workspaceID: workspace.id)
        let local = ServerLocalRepositoryFake(servers: [server], workspaces: [workspace])
        let checkpoint = ServerRemoteChangeCheckpoint(id: UUID())
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { forceFullFetch, _ in
            #expect(forceFullFetch)
            return ServerRemoteChanges(
                servers: [],
                workspaces: [],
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

        try await manager.clearLocalDataAndResync()

        #expect(manager.servers.isEmpty)
        #expect(manager.workspaces.isEmpty)
        #expect(remote.acceptedCheckpoints == [checkpoint])
        #expect(manager.stateStore.ambiguousCloudRecovery == nil)
    }

    @Test
    func clearAndResyncFailureKeepsExistingLocalSnapshot() async {
        let workspace = makeWorkspace(name: "Existing")
        let server = makeServer(workspaceID: workspace.id)
        let local = ServerLocalRepositoryFake(servers: [server], workspaces: [workspace])
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in throw ServerRemoteTestError.schema }
        let manager = makeManager(
            local: local,
            remote: remote,
            sync: ServerSyncRepositoryFake(),
            isSyncEnabled: { true }
        )

        await #expect(throws: ServerRemoteTestError.self) {
            try await manager.clearLocalDataAndResync()
        }

        #expect(manager.workspaces == [workspace])
        #expect(manager.servers == [server])
        #expect(local.workspaces == [workspace])
        #expect(local.servers == [server])
        #expect(remote.acceptedCheckpoints.isEmpty)
    }

    @Test
    func clearAndResyncPersistenceFailureKeepsExistingLocalSnapshot() async {
        let oldWorkspace = makeWorkspace(name: "Existing")
        let oldServer = makeServer(workspaceID: oldWorkspace.id)
        let remoteWorkspace = makeWorkspace(name: "Remote")
        let local = ServerLocalRepositoryFake(
            servers: [oldServer],
            workspaces: [oldWorkspace]
        )
        local.persistError = TestTransactionError.persistence
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in
            ServerRemoteChanges(
                servers: [],
                workspaces: [remoteWorkspace],
                deletedServerIDs: [],
                deletedWorkspaceIDs: [],
                isFullFetch: true,
                checkpoint: ServerRemoteChangeCheckpoint(id: UUID())
            )
        }
        let sync = ServerSyncRepositoryFake()
        let manager = makeManager(
            local: local,
            remote: remote,
            sync: sync,
            isSyncEnabled: { true }
        )

        await #expect(throws: TestTransactionError.self) {
            try await manager.clearLocalDataAndResync()
        }

        #expect(manager.workspaces == [oldWorkspace])
        #expect(manager.servers == [oldServer])
        #expect(local.workspaces == [oldWorkspace])
        #expect(local.servers == [oldServer])
        #expect(remote.acceptedCheckpoints.isEmpty)
        #expect(sync.clearCount == 0)
    }

    @Test
    func clearAndResyncQueueFailureRollsBackSnapshotAndCheckpoint() async {
        let oldWorkspace = makeWorkspace(name: "Existing")
        let oldServer = makeServer(workspaceID: oldWorkspace.id)
        let remoteWorkspace = makeWorkspace(name: "Remote")
        let local = ServerLocalRepositoryFake(
            servers: [oldServer],
            workspaces: [oldWorkspace]
        )
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in
            ServerRemoteChanges(
                servers: [],
                workspaces: [remoteWorkspace],
                deletedServerIDs: [],
                deletedWorkspaceIDs: [],
                isFullFetch: true,
                checkpoint: ServerRemoteChangeCheckpoint(id: UUID())
            )
        }
        let sync = ServerSyncRepositoryFake()
        sync.clearError = ServerSyncRepositoryTestError.rejected
        let manager = makeManager(
            local: local,
            remote: remote,
            sync: sync,
            isSyncEnabled: { true }
        )

        await #expect(throws: ServerSyncRepositoryTestError.self) {
            try await manager.clearLocalDataAndResync()
        }

        #expect(manager.workspaces == [oldWorkspace])
        #expect(manager.servers == [oldServer])
        #expect(local.workspaces == [oldWorkspace])
        #expect(local.servers == [oldServer])
        #expect(remote.acceptedCheckpoints.isEmpty)
    }
}
