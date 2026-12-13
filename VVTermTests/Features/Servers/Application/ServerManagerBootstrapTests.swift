import CloudKit
import Foundation
import Testing
@testable import VVTerm

@Suite(.serialized)
@MainActor
struct ServerManagerBootstrapTests {
    @Test
    func syncEnabledFreshInstallWaitsForRemoteStateBeforeCreatingWorkspace() {
        let local = ServerLocalRepositoryFake(servers: [], workspaces: [])
        let preferences = freshInstallPreferences()

        let manager = makeManager(
            local: local,
            preferences: preferences,
            remote: ServerRemoteRepositoryFake(isAvailable: true),
            sync: ServerSyncRepositoryFake()
        )

        #expect(manager.workspaces.isEmpty)
        #expect(local.workspaces.isEmpty)
        #expect(
            manager.stateStore.initialWorkspaceBootstrapState
                == .awaitingAuthoritativeRemoteState
        )
    }

    @Test
    func localOnlyFreshInstallCreatesOneStableInitialWorkspace() {
        let local = ServerLocalRepositoryFake(servers: [], workspaces: [])
        let preferences = freshInstallPreferences()

        let manager = makeManager(
            local: local,
            preferences: preferences,
            remote: ServerRemoteRepositoryFake(),
            sync: ServerSyncRepositoryFake(),
            isSyncEnabled: { false }
        )

        #expect(manager.workspaces.map(\.id) == [InitialWorkspaceBootstrapState.workspaceID])
        #expect(local.workspaces == manager.workspaces)
        #expect(preferences.hasResolvedInitialWorkspace)
        #expect(manager.stateStore.initialWorkspaceBootstrapState == .inactive)
    }

    @Test
    func disablingSyncCreatesOneInitialWorkspaceForFreshLocalUse() {
        var syncEnabled = true
        let local = ServerLocalRepositoryFake(servers: [], workspaces: [])
        let preferences = freshInstallPreferences()
        let manager = makeManager(
            local: local,
            preferences: preferences,
            remote: ServerRemoteRepositoryFake(isAvailable: true),
            sync: ServerSyncRepositoryFake(),
            isSyncEnabled: { syncEnabled }
        )

        syncEnabled = false
        manager.handleSyncDisabled()

        #expect(manager.workspaces.map(\.id) == [InitialWorkspaceBootstrapState.workspaceID])
        #expect(local.workspaces == manager.workspaces)
        #expect(preferences.hasResolvedInitialWorkspace)
    }

    @Test
    func disablingSyncKeepsAWorkspaceCreatedWhileRemoteLoadWasPending() async throws {
        var syncEnabled = true
        let local = ServerLocalRepositoryFake(servers: [], workspaces: [])
        let preferences = freshInstallPreferences()
        let manager = makeManager(
            local: local,
            preferences: preferences,
            remote: ServerRemoteRepositoryFake(isAvailable: true),
            sync: ServerSyncRepositoryFake(),
            isSyncEnabled: { syncEnabled }
        )
        let workspace = Workspace(id: UUID(), name: "Custom", order: 0)

        try await manager.addWorkspace(workspace, hasProAccess: false)
        syncEnabled = false
        manager.handleSyncDisabled()

        #expect(manager.workspaces.map(\.id) == [workspace.id])
        #expect(local.workspaces.map(\.id) == [workspace.id])
        #expect(preferences.hasResolvedInitialWorkspace)
    }

    @Test
    func existingRemoteWorkspacesPreventInitialWorkspaceAndRemainUnchanged() async {
        let remoteWorkspaces = [
            Workspace(id: UUID(), name: "Remote One", order: 0),
            Workspace(id: UUID(), name: "Remote Two", order: 1)
        ]
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { forceFullFetch, _ in
            #expect(forceFullFetch)
            return self.remoteChanges(workspaces: remoteWorkspaces)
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

        #expect(manager.workspaces == remoteWorkspaces)
        #expect(local.workspaces == remoteWorkspaces)
        #expect(sync.enqueuedServerMutations.isEmpty)
        #expect(preferences.hasResolvedInitialWorkspace)
        #expect(remote.acceptedCheckpoints.count == 1)
    }

    @Test
    func authoritativeEmptyRemoteStateCreatesOneInitialWorkspace() async throws {
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in self.remoteChanges() }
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

        let workspace = try #require(manager.workspaces.first)
        #expect(manager.workspaces.count == 1)
        #expect(workspace.id == InitialWorkspaceBootstrapState.workspaceID)
        #expect(local.workspaces == [workspace])
        #expect(sync.enqueuedServerMutations.isEmpty)
        #expect(remote.initialWorkspaceCandidates == [workspace])
        #expect(remote.savedWorkspaces.isEmpty)
        #expect(preferences.hasResolvedInitialWorkspace)
        #expect(remote.acceptedCheckpoints.count == 1)
        #expect(sync.drainCount == 1)
    }

    @Test
    func concurrentLoadsCreateOneInitialWorkspace() async {
        let gate = ServerCancellationIgnoringGate<ServerRemoteChanges>()
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in await gate.wait() }
        let sync = ServerSyncRepositoryFake()
        let manager = makeManager(
            local: ServerLocalRepositoryFake(servers: [], workspaces: []),
            preferences: freshInstallPreferences(),
            remote: remote,
            sync: sync
        )
        let firstLoad = Task { await manager.loadData() }
        #expect(await gate.waitUntilStarted())
        let secondLoad = Task { await manager.loadData() }
        await Task.yield()

        #expect(remote.fetchCount == 1)
        gate.resolve(remoteChanges())
        await firstLoad.value
        await secondLoad.value

        #expect(manager.workspaces.count == 1)
        #expect(sync.enqueuedServerMutations.isEmpty)
        #expect(remote.initialWorkspaceCandidates.count == 1)
    }

    @Test
    func separateFreshStartsUseTheSameInitialWorkspaceIdentity() async throws {
        let first = makeFreshEmptyRemoteManager()
        let second = makeFreshEmptyRemoteManager()

        await first.manager.loadData()
        await second.manager.loadData()

        let firstWorkspace = try #require(first.manager.workspaces.first)
        let secondWorkspace = try #require(second.manager.workspaces.first)
        #expect(firstWorkspace.id == secondWorkspace.id)
        #expect(firstWorkspace.id == InitialWorkspaceBootstrapState.workspaceID)
    }

    @Test
    func failedRemoteEstablishmentDoesNotCreateInitialWorkspace() async {
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, fetchCount in
            if fetchCount == 1 {
                throw CKError(.zoneNotFound)
            }
            return self.remoteChanges()
        }
        let preferences = freshInstallPreferences()
        let sync = ServerSyncRepositoryFake()
        let manager = makeManager(
            local: ServerLocalRepositoryFake(servers: [], workspaces: []),
            preferences: preferences,
            remote: remote,
            sync: sync
        )

        await manager.loadData()

        #expect(manager.workspaces.isEmpty)
        #expect(sync.enqueuedServerMutations.isEmpty)
        #expect(!preferences.hasResolvedInitialWorkspace)
        #expect(
            manager.stateStore.initialWorkspaceBootstrapState
                == .awaitingAuthoritativeRemoteState
        )

        await manager.loadData()

        #expect(manager.workspaces.count == 1)
        #expect(sync.enqueuedServerMutations.isEmpty)
        #expect(remote.initialWorkspaceCandidates.count == 1)
    }

    @Test
    func incompleteRemoteStateDoesNotCreateOrCompleteInitialWorkspace() async {
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in self.remoteChanges(isFullFetch: false) }
        let preferences = freshInstallPreferences()
        let sync = ServerSyncRepositoryFake()
        let manager = makeManager(
            local: ServerLocalRepositoryFake(servers: [], workspaces: []),
            preferences: preferences,
            remote: remote,
            sync: sync
        )

        await manager.loadData()

        #expect(manager.workspaces.isEmpty)
        #expect(sync.enqueuedServerMutations.isEmpty)
        #expect(remote.acceptedCheckpoints.isEmpty)
        #expect(!preferences.hasResolvedInitialWorkspace)
        #expect(
            manager.stateStore.initialWorkspaceBootstrapState
                == .awaitingAuthoritativeRemoteState
        )
    }

    @Test
    func relaunchKeepsSuccessfulInitialWorkspaceIdentity() async throws {
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in self.remoteChanges() }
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
        let initialWorkspace = try #require(manager?.workspaces.first)
        manager = nil

        remote.fetchHandler = { _, _ in self.remoteChanges(workspaces: [initialWorkspace]) }
        let relaunchedManager = makeManager(
            local: local,
            preferences: preferences,
            remote: remote,
            sync: sync
        )
        await relaunchedManager.loadData()

        #expect(relaunchedManager.workspaces == [initialWorkspace])
        #expect(sync.enqueuedServerMutations.isEmpty)
    }

    @Test
    func workspaceCreatedRemotelyAfterEmptyFetchWinsWithoutBeingOverwritten() async throws {
        let remote = ServerRemoteRepositoryFake(isAvailable: true)
        remote.fetchHandler = { _, _ in self.remoteChanges() }
        var remoteWorkspace = Workspace(
            id: InitialWorkspaceBootstrapState.workspaceID,
            name: "Renamed Remotely",
            colorHex: "#FF9500",
            order: 0
        )
        remoteWorkspace.environments = [
            ServerEnvironment(
                id: UUID(),
                name: "Remote",
                shortName: "REM",
                colorHex: "#FF9500",
                isBuiltIn: false
            )
        ]
        remote.createWorkspaceIfAbsentHandler = { _ in remoteWorkspace }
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

        #expect(manager.workspaces == [remoteWorkspace])
        #expect(local.workspaces == [remoteWorkspace])
        #expect(remote.initialWorkspaceCandidates.count == 1)
        #expect(remote.savedWorkspaces.isEmpty)
        #expect(sync.enqueuedServerMutations.isEmpty)
        #expect(preferences.hasResolvedInitialWorkspace)
    }
}
