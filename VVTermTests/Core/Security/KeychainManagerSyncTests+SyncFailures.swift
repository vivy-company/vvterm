import Foundation
import Testing
@testable import VVTerm

extension KeychainManagerSyncTests {
    @Test
    func preparingSnapshotResumesEvenWhenPersistedPreferenceIsAlreadyDisabled() throws {
        let fixture = Fixture(syncEnabled: true)
        let key = "server.\(UUID().uuidString).password"
        let value = Data("cloud".utf8)
        try fixture.credentialStore.set(value, forKey: key, scope: .iCloud)
        fixture.backing.failWrites(
            to: .deviceOnly,
            service: KeychainManager.credentialService,
            key: key
        )
        #expect(throws: InMemoryKeychainStoreBacking.Failure.writeRejected) {
            try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        }
        fixture.syncState.value = false
        fixture.backing.allowWrites(
            to: .deviceOnly,
            service: KeychainManager.credentialService,
            key: key
        )

        _ = fixture.makeRelaunchedManager(performsInitialMigration: true)

        #expect(!fixture.syncState.value)
        #expect(fixture.offlineChanges.reconciliationPhase == .remoteChanges)
        #expect(try fixture.credentialStore.get(key, scope: .deviceOnly) == value)
        #expect(try fixture.credentialStore.get(key, scope: .iCloud) == value)
    }

    @Test
    func failedEnableCopyPreservesTheLocalCredential() throws {
        let fixture = Fixture(syncEnabled: false)
        let key = "server.\(UUID().uuidString).password"
        let value = Data("local-password".utf8)
        try fixture.credentialStore.set(value, forKey: key, scope: .deviceOnly)
        fixture.backing.failWrites(to: .iCloud)

        #expect(throws: InMemoryKeychainStoreBacking.Failure.writeRejected) {
            try fixture.manager.synchronizeCredentialStorage(isEnabled: true)
        }
        #expect(try fixture.credentialStore.get(key, scope: .deviceOnly) == value)
        #expect(try fixture.credentialStore.get(key, scope: .iCloud) == nil)
    }

    @Test
    func failedEnableVerificationPreservesTheDeviceOnlyCredential() throws {
        let fixture = Fixture(syncEnabled: false)
        let key = "server.\(UUID().uuidString).password"
        let value = Data("local-password".utf8)
        try fixture.credentialStore.set(value, forKey: key, scope: .deviceOnly)
        fixture.backing.corruptReads(
            from: .iCloud,
            service: KeychainManager.credentialService,
            key: key
        )

        do {
            try fixture.manager.synchronizeCredentialStorage(isEnabled: true)
            Issue.record("Expected copy verification to fail")
        } catch KeychainError.copyVerificationFailed {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(try fixture.credentialStore.get(key, scope: .deviceOnly) == value)
    }

    @Test
    func failedSecondRemoteUnitKeepsEveryDeviceSnapshot() throws {
        let fixture = Fixture(syncEnabled: false)
        let serverID = UUID()
        let credentialKey = "server.\(serverID.uuidString).password"
        let oauthKey = "oauth.example.com"
        let credential = Data("local-password".utf8)
        let oauth = Data("local-oauth".utf8)
        try fixture.credentialStore.set(
            credential,
            forKey: credentialKey,
            scope: .deviceOnly
        )
        try fixture.oauthStore.set(oauth, forKey: oauthKey, scope: .deviceOnly)
        try fixture.offlineChanges.beginOfflineTracking(
            changes: [
                .server(serverID): .updated,
                .oauth(oauthKey): .updated
            ]
        )
        fixture.backing.failWrites(
            to: .iCloud,
            service: KeychainManager.credentialService,
            key: credentialKey
        )

        #expect(throws: InMemoryKeychainStoreBacking.Failure.writeRejected) {
            try fixture.manager.synchronizeCredentialStorage(isEnabled: true)
        }

        #expect(try fixture.credentialStore.get(credentialKey, scope: .deviceOnly) == credential)
        #expect(try fixture.credentialStore.get(credentialKey, scope: .iCloud) == nil)
        #expect(try fixture.oauthStore.get(oauthKey, scope: .deviceOnly) == oauth)
        #expect(try fixture.oauthStore.get(oauthKey, scope: .iCloud) == oauth)
        #expect(fixture.offlineChanges.reconciliationPhase == .remoteChanges)
    }

    @Test
    func repeatedDisableKeepsTheOriginalOfflineSnapshot() throws {
        let fixture = Fixture(syncEnabled: false)
        let key = "server.\(UUID().uuidString).password"
        try fixture.credentialStore.set(Data("P1".utf8), forKey: key, scope: .iCloud)

        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        try fixture.credentialStore.set(Data("P2".utf8), forKey: key, scope: .iCloud)
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)

        #expect(try fixture.credentialStore.get(key, scope: .deviceOnly) == Data("P1".utf8))
        #expect(try fixture.credentialStore.get(key, scope: .iCloud) == Data("P2".utf8))
        #expect(fixture.offlineChanges.reconciliationPhase == .remoteChanges)
    }

    @Test
    func localCleanupFailureStaysRecoverableAfterRemoteCommit() throws {
        let fixture = Fixture(syncEnabled: false)
        let server = makeServer(connectionMode: .standard, authMethod: .password)
        let passwordKey = "server.\(server.id.uuidString).password"
        let bindingKey = "server.\(server.id.uuidString).credential-binding.v1"
        try fixture.credentialStore.set(Data("P1".utf8), forKey: passwordKey, scope: .iCloud)
        try fixture.credentialStore.set(
            try JSONEncoder().encode(ServerCredentialBinding(server: server)),
            forKey: bindingKey,
            scope: .iCloud
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        try fixture.manager.storeCredentials(
            ServerCredentials(serverId: server.id, password: "P2"),
            for: server
        )
        fixture.backing.failDeletes(
            from: .deviceOnly,
            service: KeychainManager.credentialService,
            key: passwordKey
        )

        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        #expect(fixture.syncState.value)
        #expect(fixture.offlineChanges.reconciliationPhase == .localCleanup)
        #expect(try fixture.credentialStore.get(passwordKey, scope: .iCloud) == Data("P2".utf8))
        #expect(try fixture.credentialStore.get(passwordKey, scope: .deviceOnly) == Data("P2".utf8))

        fixture.backing.allowDeletes(
            from: .deviceOnly,
            service: KeychainManager.credentialService,
            key: passwordKey
        )
        let relaunchedManager = fixture.makeRelaunchedManager()
        try relaunchedManager.synchronizeCredentialStorage(isEnabled: true)

        #expect(fixture.offlineChanges.reconciliationPhase == nil)
        #expect(try fixture.credentialStore.get(passwordKey, scope: .deviceOnly) == nil)
        #expect(try fixture.credentialStore.get(passwordKey, scope: .iCloud) == Data("P2".utf8))
    }

    @Test
    func pendingLocalCleanupBuildsNewSnapshotBeforeOfflineEdits() async throws {
        let fixture = Fixture(syncEnabled: false)
        let tokenKey = "oauth.example"
        try fixture.oauthStore.setString("P1", forKey: tokenKey, scope: .iCloud)
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        let adapter = CloudflareTokenStoreAdapter(
            store: fixture.oauthStore,
            isSyncEnabled: { false },
            offlineChanges: fixture.offlineChanges
        )
        try await adapter.writeToken("P2", for: "example")
        fixture.backing.failDeletes(
            from: .deviceOnly,
            service: KeychainManager.cloudflareTokenService,
            key: tokenKey
        )

        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)
        #expect(fixture.syncState.value)
        #expect(fixture.offlineChanges.reconciliationPhase == .localCleanup)

        fixture.backing.allowDeletes(
            from: .deviceOnly,
            service: KeychainManager.cloudflareTokenService,
            key: tokenKey
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        #expect(!fixture.syncState.value)
        #expect(fixture.offlineChanges.reconciliationPhase == .remoteChanges)
        try await adapter.writeToken("P3", for: "example")
        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        #expect(try fixture.oauthStore.getString(tokenKey, scope: .iCloud) == "P3")
        #expect(try fixture.oauthStore.getString(tokenKey, scope: .deviceOnly) == nil)
        #expect(fixture.offlineChanges.reconciliationPhase == nil)
    }

    @Test
    func initialMigrationPersistsEveryDeviceUnitAsUpdatedBeforeRemoteCopy() throws {
        let fixture = Fixture(syncEnabled: false)
        let serverID = UUID()
        let passwordKey = "server.\(serverID.uuidString).password"
        let oauthKey = "oauth.example"
        try fixture.credentialStore.set(
            Data("password".utf8),
            forKey: passwordKey,
            scope: .deviceOnly
        )
        try fixture.oauthStore.set(
            Data("token".utf8),
            forKey: oauthKey,
            scope: .deviceOnly
        )
        fixture.backing.failWrites(to: .iCloud)

        #expect(throws: InMemoryKeychainStoreBacking.Failure.writeRejected) {
            try fixture.manager.synchronizeCredentialStorage(isEnabled: true)
        }

        let relaunchedStore = CredentialOfflineChangeStore(defaults: fixture.defaults)
        #expect(relaunchedStore.change(for: .server(serverID)) == .updated)
        #expect(relaunchedStore.change(for: .oauth(oauthKey)) == .updated)
        #expect(relaunchedStore.reconciliationPhase == .remoteChanges)
    }

    @Test
    func failedOfflineOAuthMarkerWriteKeepsLiveValueAndResumesFromStaging() async throws {
        let suiteName = "KeychainManagerSyncTests.rejecting.\(UUID().uuidString)"
        let defaults = CredentialStateWriteRejectingUserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fixture = Fixture(syncEnabled: false, defaults: defaults)
        let tokenKey = "oauth.example"
        try fixture.oauthStore.setString("old", forKey: tokenKey, scope: .iCloud)
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        let adapter = CloudflareTokenStoreAdapter(
            store: fixture.oauthStore,
            isSyncEnabled: { false },
            offlineChanges: fixture.offlineChanges
        )

        defaults.rejectCredentialStateWrites = true
        do {
            try await adapter.writeToken("new", for: "example")
            Issue.record("Expected the durable change marker write to fail")
        } catch CredentialOfflineChangeStoreError.persistenceFailed {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(try fixture.oauthStore.getString(tokenKey, scope: .deviceOnly) == "old")
        #expect(try fixture.oauthStore.getString(tokenKey, scope: .iCloud) == "old")
        #expect(fixture.offlineChanges.change(for: .oauth(tokenKey)) == .unchanged)

        defaults.rejectCredentialStateWrites = false
        let relaunchedManager = KeychainManager(
            store: fixture.credentialStore,
            cloudflareTokenStore: fixture.oauthStore,
            isSyncEnabled: { true },
            offlineChanges: CredentialOfflineChangeStore(defaults: defaults)
        )
        try relaunchedManager.synchronizeCredentialStorage(isEnabled: true)

        #expect(try fixture.oauthStore.getString(tokenKey, scope: .iCloud) == "new")
        #expect(try fixture.oauthStore.getString(tokenKey, scope: .deviceOnly) == nil)
    }

    @Test
    func launchResumesPendingSSHKeyWriteWhileSyncRemainsDisabled() throws {
        let suiteName = "KeychainManagerSyncTests.ssh-write.\(UUID().uuidString)"
        let defaults = CredentialStateWriteRejectingUserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fixture = Fixture(syncEnabled: true, defaults: defaults)
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)

        defaults.rejectCredentialStateWrites = true
        do {
            _ = try fixture.manager.storeSSHKeyEntry(
                name: "Interrupted",
                privateKey: Data("private".utf8),
                passphrase: "secret"
            )
            Issue.record("Expected the durable change marker write to fail")
        } catch CredentialOfflineChangeStoreError.persistenceFailed {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(fixture.offlineChanges.reconciliationPhase == .remoteChanges)

        defaults.rejectCredentialStateWrites = false
        _ = fixture.makeRelaunchedManager(performsInitialMigration: true)

        #expect(!fixture.syncState.value)
        let entries = try loadSSHLibrary(scope: .deviceOnly, from: fixture.credentialStore)
        let entry = try #require(entries.first)
        #expect(entry.name == "Interrupted")
        #expect(
            try fixture.credentialStore.get(
                "sshkey.\(entry.id.uuidString).data",
                scope: .deviceOnly
            ) == Data("private".utf8)
        )
        #expect(fixture.offlineChanges.change(for: .sshKey(entry.id)) == .updated)
        #expect(try fixture.credentialStore.keys(in: .iCloud).isEmpty)
    }

    @Test
    func launchResumesTrackedReconciliationAfterMigrationCompleted() throws {
        let fixture = Fixture(syncEnabled: false)
        let server = makeServer(connectionMode: .standard, authMethod: .password)
        let passwordKey = "server.\(server.id.uuidString).password"
        let bindingKey = "server.\(server.id.uuidString).credential-binding.v1"
        try fixture.credentialStore.set(Data("P1".utf8), forKey: passwordKey, scope: .iCloud)
        try fixture.credentialStore.set(
            try JSONEncoder().encode(ServerCredentialBinding(server: server)),
            forKey: bindingKey,
            scope: .iCloud
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        try fixture.manager.storeCredentials(
            ServerCredentials(serverId: server.id, password: "P2"),
            for: server
        )
        let previousMigrationFlag = UserDefaults.standard.object(
            forKey: KeychainManager.iCloudMigrationKey
        )
        UserDefaults.standard.set(true, forKey: KeychainManager.iCloudMigrationKey)
        defer {
            if let previousMigrationFlag {
                UserDefaults.standard.set(previousMigrationFlag, forKey: KeychainManager.iCloudMigrationKey)
            } else {
                UserDefaults.standard.removeObject(forKey: KeychainManager.iCloudMigrationKey)
            }
        }

        _ = KeychainManager(
            store: fixture.credentialStore,
            cloudflareTokenStore: fixture.oauthStore,
            isSyncEnabled: { true },
            offlineChanges: fixture.offlineChanges,
            performsInitialMigration: true
        )

        #expect(fixture.offlineChanges.reconciliationPhase == nil)
        #expect(try fixture.credentialStore.get(passwordKey, scope: .iCloud) == Data("P2".utf8))
        #expect(try fixture.credentialStore.get(passwordKey, scope: .deviceOnly) == nil)
    }
}
