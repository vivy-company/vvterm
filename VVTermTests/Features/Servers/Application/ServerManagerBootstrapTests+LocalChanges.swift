import CloudKit
import Foundation
import Testing
@testable import VVTerm

extension ServerManagerBootstrapTests {
    @Test
    func localEditWhileInitialCreateIsRunningWinsAndUsesNormalUpdate() async throws {
        let createGate = ServerCancellationIgnoringGate<Workspace>()
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in self.remoteChanges() }
        remote.createWorkspaceIfAbsentHandler = { _ in await createGate.wait() }
        let sync = ServerSyncRepositoryFake()
        let manager = makeManager(
            local: ServerLocalRepositoryFake(servers: [], workspaces: []),
            preferences: freshInstallPreferences(),
            remote: remote,
            sync: sync
        )
        let load = Task { await manager.loadData() }
        #expect(await createGate.waitUntilStarted())
        var editedWorkspace = try #require(manager.workspaces.first)
        editedWorkspace.name = "Edited While Syncing"

        try await manager.updateWorkspace(editedWorkspace)
        let remoteWorkspace = Workspace(
            id: editedWorkspace.id,
            name: "Remote Result",
            order: 0
        )
        createGate.resolve(remoteWorkspace)
        await load.value

        #expect(manager.workspaces == [editedWorkspace])
        #expect(sync.enqueuedServerMutations.count == 1)
        guard case .workspaceUpsert(let pendingWorkspace) = try #require(
            sync.enqueuedServerMutations.first
        ).payload else {
            Issue.record("Expected the local edit to replace the initial create action")
            return
        }
        #expect(pendingWorkspace == editedWorkspace)
    }

    @Test
    func failedInitialWorkspaceCreateRetriesWithoutAddingAnotherWorkspace() async throws {
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in self.remoteChanges() }
        remote.createWorkspaceIfAbsentHandler = { workspace in
            if remote.initialWorkspaceCandidates.count == 1 {
                throw ServerRemoteTestError.schema
            }
            return workspace
        }
        let local = ServerLocalRepositoryFake(servers: [], workspaces: [])
        let preferences = freshInstallPreferences()
        let sync = ServerSyncRepositoryFake()
        let manager = makeManager(
            local: local,
            preferences: preferences,
            remote: remote,
            sync: sync
        )

        await manager.loadData()

        #expect(manager.workspaces.map(\.id) == [InitialWorkspaceBootstrapState.workspaceID])
        #expect(sync.enqueuedServerMutations.count == 1)
        guard case .initialWorkspaceCreate = try #require(
            sync.enqueuedServerMutations.first
        ).payload else {
            Issue.record("Expected one pending initial workspace create")
            return
        }
        #expect(!preferences.hasResolvedInitialWorkspace)

        await manager.loadData()

        #expect(manager.workspaces.count == 1)
        #expect(remote.initialWorkspaceCandidates.count == 2)
        #expect(sync.enqueuedServerMutations.isEmpty)
        #expect(preferences.hasResolvedInitialWorkspace)
    }

    @Test
    func unresolvedInitialWorkspaceRelaunchUsesNewRemoteDataWithoutCreatingAgain() async {
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in self.remoteChanges() }
        remote.createWorkspaceIfAbsentHandler = { _ in
            throw ServerRemoteTestError.schema
        }
        let local = ServerLocalRepositoryFake(servers: [], workspaces: [])
        let preferences = freshInstallPreferences()
        let sync = ServerSyncRepositoryFake()
        var manager: ServerManager? = makeManager(
            local: local,
            preferences: preferences,
            remote: remote,
            sync: sync
        )

        await manager?.loadData()
        #expect(sync.enqueuedServerMutations.count == 1)
        preferences.hasSeenWelcome = true
        manager = nil

        let remoteWorkspace = Workspace(id: UUID(), name: "Synced Workspace", order: 0)
        remote.fetchHandler = { forceFullFetch, _ in
            #expect(forceFullFetch)
            return self.remoteChanges(workspaces: [remoteWorkspace])
        }
        let relaunchedManager = makeManager(
            local: local,
            preferences: preferences,
            remote: remote,
            sync: sync
        )

        #expect(
            relaunchedManager.stateStore.initialWorkspaceBootstrapState
                == .awaitingAuthoritativeRemoteState
        )
        await relaunchedManager.loadData()

        #expect(relaunchedManager.workspaces == [remoteWorkspace])
        #expect(local.workspaces == [remoteWorkspace])
        #expect(remote.initialWorkspaceCandidates.count == 1)
        #expect(sync.enqueuedServerMutations.isEmpty)
        #expect(preferences.hasResolvedInitialWorkspace)
    }

    @Test
    func unresolvedInitialWorkspaceWithoutPendingActionRetriesSafely() async {
        let initialWorkspace = Workspace(
            id: InitialWorkspaceBootstrapState.workspaceID,
            name: "My Servers",
            order: 0
        )
        let local = ServerLocalRepositoryFake(
            servers: [],
            workspaces: [initialWorkspace]
        )
        let preferences = freshInstallPreferences()
        preferences.hasSeenWelcome = true
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { forceFullFetch, _ in
            #expect(forceFullFetch)
            return self.remoteChanges()
        }
        let sync = ServerSyncRepositoryFake()
        let manager = makeManager(
            local: local,
            preferences: preferences,
            remote: remote,
            sync: sync
        )

        await manager.loadData()

        #expect(manager.stateStore.ambiguousCloudRecovery == nil)
        #expect(manager.workspaces.map(\.id) == [InitialWorkspaceBootstrapState.workspaceID])
        #expect(remote.initialWorkspaceCandidates.count == 1)
        #expect(sync.enqueuedServerMutations.isEmpty)
        #expect(preferences.hasResolvedInitialWorkspace)
    }

    func makeFreshEmptyRemoteManager() -> (
        manager: ServerManager,
        sync: ServerSyncRepositoryFake
    ) {
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in self.remoteChanges() }
        let sync = ServerSyncRepositoryFake()
        let manager = makeManager(
            local: ServerLocalRepositoryFake(servers: [], workspaces: []),
            preferences: freshInstallPreferences(),
            remote: remote,
            sync: sync
        )
        return (manager, sync)
    }

    func makeManager(
        local: ServerLocalRepositoryFake,
        preferences: ServerManagerPreferencesFake,
        remote: ServerRemoteRepositoryFake,
        sync: ServerSyncRepositoryFake,
        isSyncEnabled: @escaping () -> Bool = { true }
    ) -> ServerManager {
        let now = { Date(timeIntervalSinceReferenceDate: 20_000) }
        let stateStore = ServerStateStore(
            dependencies: ServerStateStoreDependencies(
                localRepository: local,
                preferences: preferences,
                isSyncEnabled: isSyncEnabled,
                now: now,
                makeID: UUID.init,
                defaultWorkspaceName: { "My Servers" }
            )
        )
        return ServerManager(
            dependencies: ServerManagerDependencies(
                stateStore: stateStore,
                remoteRepository: remote,
                syncRepository: sync,
                credentialRepository: ServerManagerCredentialRepositoryFake(),
                actionAuthorizer: ProtectedServerActionAuthorizerFake(),
                knownHosts: ServerKnownHostRepositoryFake(),
                didDeleteServerLocalData: { _ in },
                isRemoteSchemaError: { _ in false },
                now: now,
                makeID: UUID.init
            ),
            startsAutomatically: false
        )
    }

    func freshInstallPreferences() -> ServerManagerPreferencesFake {
        let preferences = ServerManagerPreferencesFake()
        preferences.hasResolvedInitialWorkspace = false
        preferences.hasSeenWelcome = false
        return preferences
    }

    func remoteChanges(
        workspaces: [Workspace] = [],
        isFullFetch: Bool = true
    ) -> ServerRemoteChanges {
        ServerRemoteChanges(
            servers: [],
            workspaces: workspaces,
            deletedServerIDs: [],
            deletedWorkspaceIDs: [],
            isFullFetch: isFullFetch,
            checkpoint: ServerRemoteChangeCheckpoint(id: UUID())
        )
    }
}
