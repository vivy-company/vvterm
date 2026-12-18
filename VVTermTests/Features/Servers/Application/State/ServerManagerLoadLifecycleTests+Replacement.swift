import Foundation
import Testing
@testable import VVTerm

extension ServerManagerLoadLifecycleTests {
    @Test
    func explicitReplacementSupersedesStuckSaveWithoutRetryingCredentials() async throws {
        let fixture = makeAmbiguousEmptyFetchFixture()
        await fixture.manager.loadData()
        let credentials = try #require(
            fixture.manager.dependencies.credentialRepository as? ServerManagerCredentialRepositoryFake
        )
        credentials.commitError = TestTransactionError.persistence
        var edited = fixture.server
        edited.name = "Not committed"
        await #expect(throws: VVTermError.self) {
            try await fixture.manager.apply(.update(edited), credentials: ServerCredentials(serverId: edited.id))
        }
        let journal = try #require(fixture.local.serverMutationJournal)
        for choice in [AmbiguousCloudRecoveryChoice.keepLocal, .uploadLocal] {
            await #expect(throws: ServerDataMutationTransactionError.recoveryPending) {
                try await fixture.manager.resolveAmbiguousCloudRecovery(choice)
            }
        }
        let local = fixture.local
        fixture.remote.fetchHandler = { forceFull, _ in
            #expect(forceFull)
            #expect(local.serverMutationJournal == journal)
            #expect(credentials.discardedTransactionIDs.isEmpty)
            return makeRemoteChanges(workspaceName: "Cloud")
        }
        try await fixture.manager.resolveAmbiguousCloudRecovery(.replaceWithCloud)
        #expect(fixture.remote.fetchForceFullModes == [false, true])
        #expect(fixture.manager.workspaces.map(\.name) == ["Cloud"])
        #expect(fixture.manager.servers.isEmpty)
        #expect(fixture.local.serverMutationJournal == nil)
        #expect(fixture.local.replacementBackup?.journal == journal)
        #expect(fixture.local.replacementBackup?.local.servers == [fixture.server])
        #expect(fixture.local.ambiguousCloudRecoveryBackup == nil)
        #expect(fixture.sync.enqueuedServerMutations.isEmpty)
        #expect(credentials.discardedTransactionIDs == [journal.plan.id])
        #expect(credentials.committedTransactionIDs.isEmpty)
        #expect(credentials.deletedServerIDs.isEmpty)
        let restarted = makeManager(
            local: fixture.local, remote: fixture.remote, sync: fixture.sync, isSyncEnabled: { true }
        )
        #expect(restarted.remoteSyncCoordinator.recoverPendingServerDataMutation() == .none)
        #expect(restarted.workspaces == fixture.manager.workspaces)
        #expect(restarted.stateStore.ambiguousCloudRecovery == nil)
    }

    @Test
    func replacementDiscardsPendingDeleteOnlyAfterACompleteFetch() async throws {
        let fixture = makeAmbiguousEmptyFetchFixture()
        await fixture.manager.loadData()
        let credentials = try #require(
            fixture.manager.dependencies.credentialRepository as? ServerManagerCredentialRepositoryFake
        )
        credentials.deleteError = TestTransactionError.persistence
        await #expect(throws: VVTermError.self) { try await fixture.manager.deleteServer(fixture.server) }
        let journal = try #require(fixture.local.serverMutationJournal)
        let checkpoint = fixture.checkpoint
        let server = fixture.server
        let workspace = fixture.workspace
        fixture.remote.fetchHandler = { _, _ in throw ServerRemoteTestError.schema }
        await #expect(throws: ServerRemoteTestError.self) {
            try await fixture.manager.resolveAmbiguousCloudRecovery(.replaceWithCloud)
        }
        fixture.remote.fetchHandler = { _, _ in
            ServerRemoteChanges(
                servers: [], workspaces: [], deletedServerIDs: [], deletedWorkspaceIDs: [],
                isFullFetch: false, checkpoint: checkpoint
            )
        }
        await #expect(throws: AmbiguousCloudRecoveryError.incompleteSnapshot) {
            try await fixture.manager.resolveAmbiguousCloudRecovery(.replaceWithCloud)
        }
        #expect(fixture.local.serverMutationJournal == journal)
        #expect(fixture.local.ambiguousCloudRecoveryBackup != nil)
        #expect(fixture.manager.servers == [fixture.server])
        #expect(fixture.remote.acceptedCheckpoints.isEmpty)
        #expect(fixture.sync.clearCount == 0)
        fixture.remote.fetchHandler = { _, _ in
            ServerRemoteChanges(
                servers: [server], workspaces: [workspace], deletedServerIDs: [],
                deletedWorkspaceIDs: [], isFullFetch: true, checkpoint: checkpoint
            )
        }
        try await fixture.manager.resolveAmbiguousCloudRecovery(.replaceWithCloud)
        #expect(fixture.manager.servers == [fixture.server])
        #expect(fixture.local.servers == [fixture.server])
        #expect(fixture.local.serverMutationJournal == nil)
        #expect(fixture.remote.acceptedCheckpoints == [fixture.checkpoint])
    }

    @Test
    func stuckWorkspaceEditOffersReplacementWithoutAnEarlierCloudConflict() async throws {
        let fixture = makeAmbiguousEmptyFetchFixture()
        fixture.sync.enqueueError = ServerSyncRepositoryTestError.rejected
        var edited = fixture.workspace
        edited.name = "Local change"
        await #expect(throws: VVTermError.self) { try await fixture.manager.updateWorkspace(edited) }
        #expect(fixture.manager.stateStore.ambiguousCloudRecovery == .decisionRequired)
        let journal = try #require(fixture.local.serverMutationJournal)
        #expect(journal.phase == .enqueueing)
        fixture.sync.enqueuedServerMutations = journal.plan.pendingMutations
        fixture.local.replacementBackupError = TestTransactionError.persistence
        await #expect(throws: TestTransactionError.self) {
            try await fixture.manager.resolveAmbiguousCloudRecovery(.replaceWithCloud)
        }
        #expect(fixture.local.serverMutationJournal == journal)
        #expect(fixture.sync.clearCount == 0)
        fixture.local.replacementBackupError = nil
        fixture.remote.acceptError = ServerRemoteTestError.schema
        await #expect(throws: ServerRemoteTestError.self) {
            try await fixture.manager.resolveAmbiguousCloudRecovery(.replaceWithCloud)
        }
        #expect(fixture.manager.workspaces.first?.name == edited.name)
        #expect(fixture.local.serverMutationJournal == journal)
        #expect(fixture.sync.enqueuedServerMutations == journal.plan.pendingMutations)
        #expect(fixture.remote.acceptedCheckpoints.isEmpty)
        fixture.remote.acceptError = nil
        try await fixture.manager.resolveAmbiguousCloudRecovery(.replaceWithCloud)
        #expect(fixture.local.replacementBackup?.journal == journal)
        #expect(fixture.local.replacementBackup?.pending == journal.plan.pendingMutations)
        #expect(fixture.sync.enqueuedServerMutations.isEmpty)
        #expect(fixture.local.workspaces.isEmpty)
    }

    @Test
    func invalidWorkspaceReferenceDoesNotReplaceLocalData() async throws {
        let fixture = makeAmbiguousEmptyFetchFixture()
        await fixture.manager.loadData()
        let server = fixture.server
        fixture.remote.fetchHandler = { _, _ in
            ServerRemoteChanges(
                servers: [server], workspaces: [], deletedServerIDs: [], deletedWorkspaceIDs: [],
                isFullFetch: true, checkpoint: ServerRemoteChangeCheckpoint(id: UUID())
            )
        }
        await #expect(throws: AmbiguousCloudRecoveryError.incompleteSnapshot) {
            try await fixture.manager.resolveAmbiguousCloudRecovery(.replaceWithCloud)
        }
        #expect(fixture.manager.servers == [server])
        #expect(fixture.local.replacementBackup == nil)
        #expect(fixture.local.ambiguousCloudRecoveryBackup != nil)
        #expect(fixture.sync.clearCount == 0)
    }

    @Test(arguments: [true, false])
    func replacementRejectsChangesDuringFetch(disableSync: Bool) async throws {
        let fixture = makeAmbiguousEmptyFetchFixture()
        await fixture.manager.loadData()
        let gate = ServerCancellationIgnoringGate<ServerRemoteChanges>()
        fixture.remote.fetchHandler = { _, _ in await gate.wait() }
        let pending = Task { try await fixture.manager.resolveAmbiguousCloudRecovery(.replaceWithCloud) }
        #expect(await gate.waitUntilStarted())
        await #expect(throws: ServerDataMutationTransactionError.recoveryPending) {
            try await fixture.manager.resolveAmbiguousCloudRecovery(.replaceWithCloud)
        }
        if disableSync {
            fixture.manager.handleSyncDisabled()
        } else {
            var edited = fixture.workspace
            edited.name = "Changed while fetching"
            try await fixture.manager.updateWorkspace(edited)
        }
        gate.resolve(makeRemoteChanges(workspaceName: "Stale"))
        await #expect(throws: (any Error).self) { try await pending.value }
        #expect(fixture.local.workspaces.first?.name == (disableSync ? fixture.workspace.name : "Changed while fetching"))
        #expect(fixture.manager.servers == [fixture.server])
        #expect(fixture.sync.clearCount == 0)
        #expect(fixture.remote.acceptedCheckpoints.isEmpty)
        #expect(fixture.local.ambiguousCloudRecoveryBackup != nil)
    }
}
