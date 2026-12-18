import Foundation
import Testing
@testable import VVTerm

@MainActor
struct ServerLocalStoreTests {
    @Test
    func missingDataIsDifferentFromAnEmptyCollection() throws {
        let fixture = try makeDefaults()
        let defaults = fixture.defaults
        defer { defaults.removePersistentDomain(forName: fixture.suiteName) }
        let store = ServerLocalStore(defaults: defaults)

        guard case .missing = store.loadServers() else {
            Issue.record("Expected missing server data")
            return
        }

        try store.storeServers([])
        guard case .loaded(let servers) = store.loadServers() else {
            Issue.record("Expected a stored empty server collection")
            return
        }
        #expect(servers.isEmpty)
    }

    @Test
    func corruptDataIsQuarantinedBeforeAReplacementWrite() throws {
        let fixture = try makeDefaults()
        let defaults = fixture.defaults
        defer { defaults.removePersistentDomain(forName: fixture.suiteName) }
        let corruptData = Data("not-json".utf8)
        defaults.set(corruptData, forKey: ServerLocalStore.serversStorageKey)
        let store = ServerLocalStore(defaults: defaults)

        guard case .unreadable(let issue) = store.loadServers() else {
            Issue.record("Expected unreadable server data")
            return
        }

        #expect(defaults.data(forKey: issue.quarantineKey) == corruptData)
        try store.storeServers([])
        #expect(defaults.data(forKey: issue.quarantineKey) == corruptData)
    }

    @Test
    func incompatibleWorkspaceDataIsQuarantined() throws {
        let fixture = try makeDefaults()
        let defaults = fixture.defaults
        defer { defaults.removePersistentDomain(forName: fixture.suiteName) }
        let incompatibleData = try JSONSerialization.data(
            withJSONObject: [["id": UUID().uuidString, "unknown": true]]
        )
        defaults.set(incompatibleData, forKey: ServerLocalStore.workspacesStorageKey)
        let store = ServerLocalStore(defaults: defaults)

        guard case .unreadable(let issue) = store.loadWorkspaces() else {
            Issue.record("Expected incompatible workspace data")
            return
        }

        #expect(issue.collection == .workspaces)
        #expect(defaults.data(forKey: issue.quarantineKey) == incompatibleData)
    }

    @Test
    func repeatedDecodeFailuresKeepTheFirstQuarantineCopy() throws {
        let fixture = try makeDefaults()
        let defaults = fixture.defaults
        defer { defaults.removePersistentDomain(forName: fixture.suiteName) }
        let firstData = Data("first-corrupt-copy".utf8)
        let secondData = Data("second-corrupt-copy".utf8)
        defaults.set(firstData, forKey: ServerLocalStore.serversStorageKey)
        let store = ServerLocalStore(defaults: defaults)

        guard case .unreadable(let firstIssue) = store.loadServers() else {
            Issue.record("Expected the first decode failure")
            return
        }
        defaults.set(secondData, forKey: ServerLocalStore.serversStorageKey)
        guard case .unreadable = store.loadServers() else {
            Issue.record("Expected the second decode failure")
            return
        }

        #expect(defaults.data(forKey: firstIssue.quarantineKey) == firstData)
    }

    @Test
    func repositoryPersistsLoadsAndClearsOneCollectionSnapshot() throws {
        let fixture = try makeDefaults()
        let defaults = fixture.defaults
        defer { defaults.removePersistentDomain(forName: fixture.suiteName) }
        let store = ServerLocalStore(defaults: defaults)
        let workspace = Workspace(name: "Workspace", order: 0)
        let server = Server(
            workspaceId: workspace.id,
            name: "Server",
            host: "server.example.test",
            username: "root",
            wakeOnLANConfiguration: WakeOnLANConfiguration(
                macAddress: try WakeOnLANMACAddress("00:11:22:33:44:55")
            ),
            autoWakeOnLANEnabled: true
        )

        try store.persist(servers: [server], workspaces: [workspace])
        let snapshot = store.loadSnapshot()

        guard case .loaded(let loadedServers) = snapshot.servers,
              case .loaded(let loadedWorkspaces) = snapshot.workspaces else {
            Issue.record("Expected one complete local repository snapshot")
            return
        }
        #expect(loadedServers == [server])
        #expect(loadedServers.first?.wakeOnLANConfiguration == server.wakeOnLANConfiguration)
        #expect(loadedServers.first?.autoWakeOnLANEnabled == true)
        #expect(loadedWorkspaces == [workspace])

        try store.clearServerData()
        guard case .missing = store.loadSnapshot().servers,
              case .missing = store.loadSnapshot().workspaces else {
            Issue.record("Expected cleared repository collections")
            return
        }
    }

    @Test
    func normalPersistenceIsRejectedWhileServerDataJournalExists() throws {
        let fixture = try makeDefaults()
        let defaults = fixture.defaults
        defer { defaults.removePersistentDomain(forName: fixture.suiteName) }
        let store = ServerLocalStore(defaults: defaults)
        let workspace = Workspace(name: "Workspace", order: 0)
        let server = Server(
            workspaceId: workspace.id,
            name: "Server",
            host: "server.example.test",
            username: "root"
        )
        let plan = ServerDataMutationPlan(
            id: UUID(),
            previousServers: [server],
            previousWorkspaces: [workspace],
            resultingServers: [server],
            resultingWorkspaces: [workspace],
            pendingMutation: ServerPendingMutation(
                id: UUID(),
                payload: .serverUpsert(server),
                createdAt: .distantPast
            ),
            credentialAction: .delete([server])
        )
        try store.storeServerDataMutationJournal(
            ServerDataMutationJournal(plan: plan)
        )

        #expect(throws: ServerLocalStoreError.serverDataMutationPending) {
            try store.persist(servers: [], workspaces: [])
        }
        #expect(throws: ServerLocalStoreError.serverDataMutationPending) {
            try store.clearServerData()
        }

        try store.materializeServerDataMutation(plan)
        guard case .loaded(let servers) = store.loadServers() else {
            Issue.record("Expected transaction state")
            return
        }
        #expect(servers == plan.previousServers)
    }

    @Test
    func ambiguousCloudRecoveryBackupSurvivesRestartAndKeepsFirstSnapshot() throws {
        let fixture = try makeDefaults()
        let defaults = fixture.defaults
        defer { defaults.removePersistentDomain(forName: fixture.suiteName) }
        let workspace = Workspace(name: "Original", order: 0)
        let server = Server(
            workspaceId: workspace.id,
            name: "Server",
            host: "server.example.test",
            username: "root"
        )
        let backup = AmbiguousCloudRecoveryBackup(
            servers: [server],
            workspaces: [workspace]
        )
        let store = ServerLocalStore(defaults: defaults)

        try store.storeAmbiguousCloudRecoveryBackup(backup)
        try store.storeAmbiguousCloudRecoveryBackup(
            AmbiguousCloudRecoveryBackup(
                servers: [],
                workspaces: []
            )
        )

        let restartedStore = ServerLocalStore(defaults: defaults)
        #expect(try restartedStore.loadAmbiguousCloudRecoveryBackup() == backup)

        try restartedStore.clearAmbiguousCloudRecoveryBackup()
        #expect(try store.loadAmbiguousCloudRecoveryBackup() == nil)
    }

    @Test
    func lostCredentialStagingRestoresPreviousSnapshotBeforeUnblockingWrites() throws {
        let fixture = try makeDefaults()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let store = ServerLocalStore(defaults: fixture.defaults)
        let keys = KeychainManagerSyncTests.Fixture(syncEnabled: false, defaults: fixture.defaults)
        let queue = ServerSyncRepositoryFake()
        let workspace = Workspace(name: "Local", order: 0)
        let original = Server(
            workspaceId: workspace.id, name: "Local", host: "/tmp/test.sock",
            username: "", connectionMode: .rex, updatedAt: .distantPast
        )
        var edited = original
        edited.updatedAt = Date(timeIntervalSinceReferenceDate: 100)
        let backup = AmbiguousCloudRecoveryBackup(servers: [original], workspaces: [workspace])
        try store.storeAmbiguousCloudRecoveryBackup(backup)
        let id = UUID()
        let plan = ServerDataMutationPlan(
            id: id, previousServers: [original], previousWorkspaces: [workspace],
            resultingServers: [edited], resultingWorkspaces: [workspace],
            pendingMutation: ServerPendingMutation(id: UUID(), payload: .serverUpsert(edited), createdAt: edited.updatedAt),
            credentialAction: .replace(transactionID: id, previousServer: original, server: edited)
        )
        var journal = ServerDataMutationJournal(plan: plan)
        journal.didPrepareCredentials = true
        journal.didMaterializeLocalState = true
        try store.materializeServerDataMutation(plan)
        try store.storeServerDataMutationJournal(journal)

        let transaction = ServerDataMutationTransaction(store: store, mutationQueue: queue, credentials: keys.manager)
        let resumed = try transaction.resumePending()
        #expect(resumed == nil)
        #expect(try store.loadServerDataMutationJournal() == nil)
        #expect(try store.loadAmbiguousCloudRecoveryBackup() == backup)
        #expect(queue.enqueuedServerMutations.isEmpty)
        guard case .loaded(let servers) = store.loadServers() else {
            Issue.record("Missing original server")
            return
        }
        #expect(servers == [original])
        try store.persist(servers: [], workspaces: [workspace])
    }

    @Test
    func missingStagingCannotRebindNewCredentialsToTheOldHost() throws {
        let fixture = try makeDefaults()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let keys = KeychainManagerSyncTests.Fixture(syncEnabled: false, defaults: fixture.defaults)
        let original = Server(workspaceId: UUID(), name: "Test", host: "old.example.test", username: "test")
        var edited = original
        edited.host = "new.example.test"
        let credentials = ServerCredentials(serverId: edited.id, password: "test-only")
        try keys.manager.storeCredentials(credentials, for: edited)

        #expect(throws: KeychainError.self) {
            try keys.manager.commitServerCredentialTransaction(id: UUID(), previousServer: original, server: edited)
        }
        #expect(try keys.manager.credentialStorageResolution(for: edited)?.bindingMatches == true)
        #expect(try keys.manager.getCredentials(for: edited).password == credentials.password)
    }

    @Test
    func cloudReplacementRollsBackAllKeysOnFailedCommitAndKeepsOneVerifiedBackup() throws {
        let fixture = try makeDefaults()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let store = ServerLocalStore(defaults: fixture.defaults)
        let workspace = Workspace(name: "Local", order: 0)
        let server = Server(workspaceId: workspace.id, name: "Local", host: "local.test", username: "test")
        let local = AmbiguousCloudRecoveryBackup(servers: [server], workspaces: [workspace])
        let original = AmbiguousCloudRecoveryBackup(servers: [], workspaces: [workspace])
        let cloud = AmbiguousCloudRecoveryBackup(servers: [], workspaces: [])
        try store.persist(servers: [server], workspaces: [workspace])
        try store.storeAmbiguousCloudRecoveryBackup(original)
        let deletion = ServerPendingMutation(id: UUID(), payload: .serverDelete(server), createdAt: .distantPast)
        let plan = ServerDataMutationPlan(
            id: UUID(), previousServers: [server], previousWorkspaces: [workspace],
            resultingServers: [], resultingWorkspaces: [workspace], pendingMutation: deletion,
            credentialAction: .delete([server])
        )
        var journal = ServerDataMutationJournal(plan: plan)
        journal.didMaterializeLocalState = true
        try store.storeServerDataMutationJournal(journal)
        try store.materializeServerDataMutation(plan)
        let backup = ServerCloudReplacementBackup(local: local, journal: journal, pending: [deletion], original: original)
        let before = fixture.defaults.persistentDomain(forName: fixture.suiteName) as NSDictionary?
        #expect(throws: TestTransactionError.self) {
            try store.replaceFromCloud(cloud, backingUp: backup) {
                #expect(try store.loadCloudReplacementBackup() == backup)
                throw TestTransactionError.persistence
            }
        }
        #expect(fixture.defaults.persistentDomain(forName: fixture.suiteName) as NSDictionary? == before)
        try store.replaceFromCloud(cloud, backingUp: backup) {}
        let reopened = ServerLocalStore(defaults: fixture.defaults)
        #expect(try reopened.loadCloudReplacementBackup() == backup)
        #expect(try reopened.loadAmbiguousCloudRecoveryBackup() == nil)
        #expect(try reopened.loadServerDataMutationJournal() == nil)
        guard case .loaded(let workspaces) = reopened.loadWorkspaces() else {
            Issue.record("Missing replacement workspaces")
            return
        }
        #expect(workspaces.isEmpty)
    }

    private func makeDefaults() throws -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "ServerLocalStoreTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suiteName)), suiteName)
    }
}
