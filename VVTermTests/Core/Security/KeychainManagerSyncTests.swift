import Foundation
import Testing
@testable import VVTerm

@MainActor
@Suite(.serialized)
struct KeychainManagerSyncTests {
    @Test
    func settingsSaveEncryptedKeysAndRejectWrongImportPassphrases() async throws {
        let fixture = Fixture(syncEnabled: false)
        let coordinator = SSHKeySettingsLiveComposition.makeCoordinator(keychain: fixture.manager)
        let pass = UUID().uuidString
        let saved = await coordinator.generateAndStoreKey(name: "New", passphrase: pass, keyType: .composite)
        let entry = try #require(saved)
        let stored = try #require(try fixture.manager.getStoredSSHKeyData(for: entry.id))
        #expect(throws: SSHKeyGeneratorError.self) {
            _ = try SSHKeyGenerator.inspect(stored.key, passphrase: nil)
        }
        let invalid = await coordinator.storeImportedKey(
            name: "Wrong", privateKey: stored.key, passphrase: UUID().uuidString
        )
        #expect(invalid == nil)
        #expect(coordinator.failure(for: .importKey) == .invalidKeyData)
        #expect(fixture.manager.getStoredSSHKeys().count == 1)
        let imported = await coordinator.storeImportedKey(name: "OK", privateKey: stored.key, passphrase: pass)
        #expect(imported?.keyType == .composite)
        #expect(imported?.publicKey == entry.publicKey?.split(separator: " ").prefix(2).joined(separator: " "))
    }

    @Test(arguments: [false, true])
    func legacyProtectionKeepsServerAndLibraryInSync(sync: Bool) async throws {
        let fixture = Fixture(syncEnabled: sync)
        let key = try SSHKeyGenerator.generate(type: .ed25519, passphrase: nil)
        let pass = UUID().uuidString
        let entry = try fixture.manager.storeSSHKeyEntry(
            name: "Work", privateKey: key.privateKey, passphrase: pass,
            keyType: .ed25519, publicKey: key.publicKey
        )
        let server = makeServer(connectionMode: .standard, authMethod: .sshKeyWithPassphrase)
        var credentials = ServerCredentials(serverId: server.id)
        credentials.privateKey = key.privateKey
        credentials.passphrase = pass
        try fixture.manager.storeCredentials(credentials, for: server)

        try await fixture.manager.protectLegacySSHKeys()
        let stored = try #require(try fixture.manager.getStoredSSHKeyData(for: entry.id))
        #expect(stored.key != key.privateKey)
        #expect(try SSHKeyGenerator.inspect(stored.key, passphrase: pass).publicKey == key.publicKey)
        #expect(try fixture.manager.getCredentials(for: server).privateKey == stored.key)
        try await fixture.manager.protectLegacySSHKeys()
        #expect(try fixture.manager.getStoredSSHKeyData(for: entry.id)?.key == stored.key)
    }

    @Test
    func enablingSyncCopiesEverySelectedCredentialBeforeRemovingLocalCopies() throws {
        let fixture = Fixture(syncEnabled: false)
        let server = makeServer(connectionMode: .cloudflare, authMethod: .sshKeyWithPassphrase)
        let reusableKeyID = UUID()
        let binding = try JSONEncoder().encode(ServerCredentialBinding(server: server))
        let index = try JSONEncoder().encode([
            SSHKeyEntry(id: reusableKeyID, name: "Reusable", hasPassphrase: true)
        ])
        let credentialValues: [String: Data] = [
            "server.\(server.id.uuidString).password": Data("password".utf8),
            "server.\(server.id.uuidString).sshkey": Data("private".utf8),
            "server.\(server.id.uuidString).passphrase": Data("passphrase".utf8),
            "server.\(server.id.uuidString).publickey": Data("public".utf8),
            "server.\(server.id.uuidString).cloudflare.clientid": Data("client-id".utf8),
            "server.\(server.id.uuidString).cloudflare.clientsecret": Data("client-secret".utf8),
            "server.\(server.id.uuidString).credential-binding.v1": binding,
            "vvterm.sshkeys.index": index,
            "sshkey.\(reusableKeyID.uuidString).data": Data("library-private".utf8),
            "sshkey.\(reusableKeyID.uuidString).passphrase": Data("library-passphrase".utf8)
        ]
        for (key, value) in credentialValues {
            try fixture.credentialStore.set(value, forKey: key, scope: .deviceOnly)
        }
        try fixture.credentialStore.set(
            Data("device-id".utf8),
            forKey: "vvterm.deviceId",
            scope: .deviceOnly
        )
        try fixture.oauthStore.set(
            Data("oauth-token".utf8),
            forKey: "oauth.example.com",
            scope: .deviceOnly
        )

        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        for (key, value) in credentialValues {
            #expect(try fixture.credentialStore.get(key, scope: .deviceOnly) == nil)
            let storedCloudValue = try fixture.credentialStore.get(key, scope: .iCloud)
            let cloudValue = try #require(storedCloudValue)
            if key == "vvterm.sshkeys.index" {
                #expect(
                    try JSONDecoder().decode([SSHKeyEntry].self, from: cloudValue)
                        == JSONDecoder().decode([SSHKeyEntry].self, from: value)
                )
            } else if key.hasSuffix(".credential-binding.v1") {
                #expect(
                    try JSONDecoder().decode(ServerCredentialBinding.self, from: cloudValue)
                        == JSONDecoder().decode(ServerCredentialBinding.self, from: value)
                )
            } else {
                #expect(cloudValue == value, "Cloud value mismatch for \(key)")
            }
        }
        #expect(
            try fixture.oauthStore.get("oauth.example.com", scope: .iCloud)
                == Data("oauth-token".utf8)
        )
        #expect(
            try fixture.oauthStore.get("oauth.example.com", scope: .deviceOnly) == nil
        )
        #expect(
            try fixture.credentialStore.get("vvterm.deviceId", scope: .iCloud) == nil
        )
    }

    @Test
    func disablingSyncCopiesCloudCredentialsWithoutRemovingOtherDevicesCopy() throws {
        let fixture = Fixture(syncEnabled: true)
        let key = "server.\(UUID().uuidString).password"
        let value = Data("cloud-password".utf8)
        try fixture.credentialStore.set(value, forKey: key, scope: .iCloud)
        try fixture.oauthStore.set(
            Data("oauth-token".utf8),
            forKey: "oauth.example.com",
            scope: .iCloud
        )

        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)

        #expect(try fixture.credentialStore.get(key, scope: .deviceOnly) == value)
        #expect(try fixture.credentialStore.get(key, scope: .iCloud) == value)
        #expect(
            try fixture.oauthStore.get("oauth.example.com", scope: .deviceOnly)
                == Data("oauth-token".utf8)
        )
        #expect(
            try fixture.oauthStore.get("oauth.example.com", scope: .iCloud)
                == Data("oauth-token".utf8)
        )
        #expect(!fixture.syncState.value)
        #expect(!fixture.offlineChanges.requiresSyncDisableCommit)
    }

    @Test
    func removingCloudCredentialsKeepsLocalCopiesAndRestoresThemWhenSyncReturns() throws {
        let fixture = Fixture(syncEnabled: true)
        let server = makeServer(connectionMode: .standard, authMethod: .password)
        let passwordKey = "server.\(server.id.uuidString).password"
        let bindingKey = "server.\(server.id.uuidString).credential-binding.v1"
        let binding = try JSONEncoder().encode(ServerCredentialBinding(server: server))
        let reusableKeyID = UUID()
        let sshIndexKey = "vvterm.sshkeys.index"
        let sshDataKey = "sshkey.\(reusableKeyID.uuidString).data"
        let sshIndex = try JSONEncoder().encode([
            SSHKeyEntry(id: reusableKeyID, name: "Reusable", hasPassphrase: false)
        ])
        let oauthKey = "oauth.example.com"

        try fixture.credentialStore.set(Data("password".utf8), forKey: passwordKey, scope: .iCloud)
        try fixture.credentialStore.set(binding, forKey: bindingKey, scope: .iCloud)
        try fixture.credentialStore.set(sshIndex, forKey: sshIndexKey, scope: .iCloud)
        try fixture.credentialStore.set(Data("private".utf8), forKey: sshDataKey, scope: .iCloud)
        try fixture.oauthStore.set(Data("token".utf8), forKey: oauthKey, scope: .iCloud)

        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        try fixture.manager.removeCredentialsFromICloud()

        #expect(try fixture.credentialStore.get(passwordKey, scope: .iCloud) == nil)
        #expect(try fixture.credentialStore.get(bindingKey, scope: .iCloud) == nil)
        #expect(try fixture.credentialStore.get(sshIndexKey, scope: .iCloud) == nil)
        #expect(try fixture.credentialStore.get(sshDataKey, scope: .iCloud) == nil)
        #expect(try fixture.oauthStore.get(oauthKey, scope: .iCloud) == nil)
        #expect(try fixture.credentialStore.get(passwordKey, scope: .deviceOnly) == Data("password".utf8))
        #expect(try fixture.credentialStore.get(sshDataKey, scope: .deviceOnly) == Data("private".utf8))
        #expect(try fixture.oauthStore.get(oauthKey, scope: .deviceOnly) == Data("token".utf8))
        #expect(fixture.offlineChanges.change(for: .server(server.id)) == .updated)
        #expect(fixture.offlineChanges.change(for: .sshKey(reusableKeyID)) == .updated)
        #expect(fixture.offlineChanges.change(for: .oauth(oauthKey)) == .updated)

        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        #expect(try fixture.credentialStore.get(passwordKey, scope: .iCloud) == Data("password".utf8))
        #expect(try fixture.credentialStore.get(bindingKey, scope: .iCloud) == binding)
        #expect(try fixture.credentialStore.get(sshDataKey, scope: .iCloud) == Data("private".utf8))
        #expect(try fixture.oauthStore.get(oauthKey, scope: .iCloud) == Data("token".utf8))
        #expect(try fixture.credentialStore.get(passwordKey, scope: .deviceOnly) == nil)
    }

    @Test
    func cloudRemovalPreservesAnInterruptedOfflineDeletion() throws {
        let fixture = Fixture(syncEnabled: true)
        let server = makeServer(connectionMode: .standard, authMethod: .password)
        let passwordKey = "server.\(server.id.uuidString).password"
        let bindingKey = "server.\(server.id.uuidString).credential-binding.v1"
        let binding = try JSONEncoder().encode(ServerCredentialBinding(server: server))
        try fixture.credentialStore.set(
            Data("password".utf8),
            forKey: passwordKey,
            scope: .iCloud
        )
        try fixture.credentialStore.set(binding, forKey: bindingKey, scope: .iCloud)
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        fixture.backing.failDeletes(
            from: .deviceOnly,
            service: KeychainManager.credentialService,
            key: bindingKey
        )

        #expect(throws: InMemoryKeychainStoreBacking.Failure.deleteRejected) {
            try fixture.manager.deleteCredentials(for: server.id)
        }
        #expect(fixture.offlineChanges.change(for: .server(server.id)) == .deleted)
        #expect(try fixture.credentialStore.get(bindingKey, scope: .deviceOnly) == binding)

        try fixture.manager.removeCredentialsFromICloud()

        #expect(fixture.offlineChanges.change(for: .server(server.id)) == .deleted)
        #expect(try fixture.credentialStore.get(bindingKey, scope: .iCloud) == nil)

        fixture.backing.allowDeletes(
            from: .deviceOnly,
            service: KeychainManager.credentialService,
            key: bindingKey
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        #expect(try fixture.credentialStore.get(passwordKey, scope: .iCloud) == nil)
        #expect(try fixture.credentialStore.get(bindingKey, scope: .iCloud) == nil)
        #expect(try fixture.credentialStore.get(bindingKey, scope: .deviceOnly) == nil)
    }

    @Test
    func removingCloudCredentialsRequiresSyncToBeDisabled() throws {
        let fixture = Fixture(syncEnabled: true)

        #expect(throws: CredentialSyncError.syncMustBeDisabled) {
            try fixture.manager.removeCredentialsFromICloud()
        }
    }

    @Test
    func failedOfflineSnapshotKeepsPreferenceEnabledAndExistingDeviceValues() throws {
        let fixture = Fixture(syncEnabled: true)
        let serverID = UUID()
        let cloudKey = "server.\(serverID.uuidString).password"
        let staleKey = "server.\(UUID().uuidString).password"
        try fixture.credentialStore.set(
            Data("cloud".utf8),
            forKey: cloudKey,
            scope: .iCloud
        )
        try fixture.credentialStore.set(
            Data("stale".utf8),
            forKey: staleKey,
            scope: .deviceOnly
        )
        fixture.backing.failWrites(
            to: .deviceOnly,
            service: KeychainManager.credentialService,
            key: cloudKey
        )

        #expect(throws: InMemoryKeychainStoreBacking.Failure.writeRejected) {
            try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        }

        #expect(fixture.syncState.value)
        #expect(fixture.offlineChanges.reconciliationPhase == .preparingOfflineSnapshot)
        #expect(try fixture.credentialStore.get(staleKey, scope: .deviceOnly) == Data("stale".utf8))
        #expect(try fixture.credentialStore.get(cloudKey, scope: .iCloud) == Data("cloud".utf8))
    }

    @Test
    func interruptedServerBundleCopyResumesBeforeSyncBecomesDisabled() throws {
        let fixture = Fixture(syncEnabled: true)
        let server = makeServer(
            connectionMode: .standard,
            authMethod: .sshKeyWithPassphrase
        )
        let prefix = "server.\(server.id.uuidString)"
        let values: [String: Data] = [
            "\(prefix).credential-binding.v1": try JSONEncoder().encode(
                ServerCredentialBinding(server: server)
            ),
            "\(prefix).passphrase": Data("passphrase".utf8),
            "\(prefix).publickey": Data("public".utf8),
            "\(prefix).sshkey": Data("private".utf8)
        ]
        for (key, value) in values {
            try fixture.credentialStore.set(value, forKey: key, scope: .iCloud)
        }
        let rejectedKey = "\(prefix).publickey"
        fixture.backing.failWrites(
            to: .deviceOnly,
            service: KeychainManager.credentialService,
            key: rejectedKey
        )

        #expect(throws: InMemoryKeychainStoreBacking.Failure.writeRejected) {
            try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        }
        #expect(fixture.syncState.value)
        #expect(fixture.offlineChanges.reconciliationPhase == .preparingOfflineSnapshot)
        #expect(try fixture.credentialStore.get("\(prefix).passphrase", scope: .deviceOnly) != nil)
        #expect(try fixture.credentialStore.get(rejectedKey, scope: .deviceOnly) == nil)

        fixture.backing.allowWrites(
            to: .deviceOnly,
            service: KeychainManager.credentialService,
            key: rejectedKey
        )
        _ = fixture.makeRelaunchedManager(performsInitialMigration: true)

        #expect(!fixture.syncState.value)
        #expect(fixture.offlineChanges.reconciliationPhase == .remoteChanges)
        #expect(!fixture.offlineChanges.requiresSyncDisableCommit)
        for (key, value) in values {
            #expect(try fixture.credentialStore.get(key, scope: .deviceOnly) == value)
            #expect(try fixture.credentialStore.get(key, scope: .iCloud) == value)
        }

        let relaunchedManager = fixture.makeRelaunchedManager()
        try relaunchedManager.synchronizeCredentialStorage(isEnabled: true)
        #expect(fixture.syncState.value)
        for (key, value) in values {
            #expect(try fixture.credentialStore.get(key, scope: .iCloud) == value)
        }
    }
}
