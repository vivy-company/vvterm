import Foundation
import Testing
@testable import VVTerm

extension KeychainManagerSyncTests {
    @Test
    func disabledSyncDoesNotReadTheCopyOwnedByOtherDevices() throws {
        let fixture = Fixture(syncEnabled: false)
        let server = makeServer(connectionMode: .standard, authMethod: .password)
        let prefix = "server.\(server.id.uuidString)"
        try fixture.credentialStore.set(
            Data("cloud-password".utf8),
            forKey: "\(prefix).password",
            scope: .iCloud
        )
        try fixture.credentialStore.set(
            try JSONEncoder().encode(ServerCredentialBinding(server: server)),
            forKey: "\(prefix).credential-binding.v1",
            scope: .iCloud
        )

        let credentials = try fixture.manager.getCredentials(for: server)

        #expect(credentials.password == nil)
        #expect(!(try fixture.manager.hasCredentials(for: server)))
    }

    @Test
    func unchangedOfflineSnapshotDoesNotOverwriteNewerCloudCredentials() throws {
        let fixture = Fixture(syncEnabled: false)
        let server = makeServer(connectionMode: .standard, authMethod: .password)
        let passwordKey = "server.\(server.id.uuidString).password"
        let bindingKey = "server.\(server.id.uuidString).credential-binding.v1"
        let binding = try JSONEncoder().encode(ServerCredentialBinding(server: server))
        try fixture.credentialStore.set(Data("P1".utf8), forKey: passwordKey, scope: .iCloud)
        try fixture.credentialStore.set(binding, forKey: bindingKey, scope: .iCloud)

        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        try fixture.credentialStore.set(Data("P2".utf8), forKey: passwordKey, scope: .iCloud)
        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        #expect(try fixture.credentialStore.get(passwordKey, scope: .iCloud) == Data("P2".utf8))
        #expect(try fixture.credentialStore.get(passwordKey, scope: .deviceOnly) == nil)
    }

    @Test
    func explicitOfflineUpdateReplacesCloudCredentialBundle() throws {
        let fixture = Fixture(syncEnabled: false)
        let server = makeServer(connectionMode: .standard, authMethod: .password)
        let passwordKey = "server.\(server.id.uuidString).password"
        let bindingKey = "server.\(server.id.uuidString).credential-binding.v1"
        let binding = try JSONEncoder().encode(ServerCredentialBinding(server: server))
        try fixture.credentialStore.set(Data("P1".utf8), forKey: passwordKey, scope: .iCloud)
        try fixture.credentialStore.set(binding, forKey: bindingKey, scope: .iCloud)

        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        try fixture.credentialStore.set(Data("P2".utf8), forKey: passwordKey, scope: .iCloud)
        try fixture.manager.storeCredentials(
            ServerCredentials(serverId: server.id, password: "P3"),
            for: server
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        #expect(try fixture.credentialStore.get(passwordKey, scope: .iCloud) == Data("P3".utf8))
        let storedCloudBinding = try fixture.credentialStore.get(bindingKey, scope: .iCloud)
        let cloudBindingData = try #require(storedCloudBinding)
        #expect(
            try JSONDecoder().decode(ServerCredentialBinding.self, from: cloudBindingData)
                == ServerCredentialBinding(server: server)
        )
        #expect(try fixture.credentialStore.get(passwordKey, scope: .deviceOnly) == nil)
    }

    @Test
    func explicitOfflineDeletionCannotReturnWhenSyncIsEnabled() throws {
        let fixture = Fixture(syncEnabled: false)
        let server = makeServer(connectionMode: .standard, authMethod: .password)
        let passwordKey = "server.\(server.id.uuidString).password"
        let bindingKey = "server.\(server.id.uuidString).credential-binding.v1"
        let binding = try JSONEncoder().encode(ServerCredentialBinding(server: server))
        try fixture.credentialStore.set(Data("P1".utf8), forKey: passwordKey, scope: .iCloud)
        try fixture.credentialStore.set(binding, forKey: bindingKey, scope: .iCloud)

        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        try fixture.manager.deleteCredentials(for: server.id)
        try fixture.credentialStore.set(Data("stale".utf8), forKey: passwordKey, scope: .iCloud)
        try fixture.credentialStore.set(binding, forKey: bindingKey, scope: .iCloud)
        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        #expect(try fixture.credentialStore.get(passwordKey, scope: .iCloud) == nil)
        #expect(try fixture.credentialStore.get(bindingKey, scope: .iCloud) == nil)
        #expect(try fixture.credentialStore.get(passwordKey, scope: .deviceOnly) == nil)
    }

    @Test
    func offlineSSHKeyRenameKeepsAKeyAddedByAnotherDevice() throws {
        let fixture = Fixture(syncEnabled: false)
        let keyX = SSHKeyEntry(
            id: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!,
            name: "Key X",
            hasPassphrase: false
        )
        let keyY = SSHKeyEntry(
            id: UUID(uuidString: "20000000-0000-0000-0000-000000000002")!,
            name: "Key Y",
            hasPassphrase: false
        )
        try storeSSHLibrary(
            entries: [keyX],
            privateKeys: [keyX.id: Data("private-x".utf8)],
            scope: .iCloud,
            in: fixture.credentialStore
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)

        try storeSSHLibrary(
            entries: [keyX, keyY],
            privateKeys: [
                keyX.id: Data("private-x".utf8),
                keyY.id: Data("private-y".utf8)
            ],
            scope: .iCloud,
            in: fixture.credentialStore
        )
        try fixture.manager.updateStoredSSHKeyName(keyX.id, name: "Renamed X")
        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        let cloudEntries = try loadSSHLibrary(scope: .iCloud, from: fixture.credentialStore)
        #expect(cloudEntries.first(where: { $0.id == keyX.id })?.name == "Renamed X")
        #expect(cloudEntries.contains(where: { $0.id == keyY.id }))
        #expect(
            try fixture.credentialStore.get(
                "sshkey.\(keyY.id.uuidString).data",
                scope: .iCloud
            ) == Data("private-y".utf8)
        )
    }

    @Test
    func offlineSSHKeyDeletionRemovesOnlyThatKey() throws {
        let fixture = Fixture(syncEnabled: false)
        let keyX = SSHKeyEntry(id: UUID(), name: "Key X", hasPassphrase: false)
        let keyY = SSHKeyEntry(id: UUID(), name: "Key Y", hasPassphrase: false)
        try storeSSHLibrary(
            entries: [keyX, keyY],
            privateKeys: [
                keyX.id: Data("private-x".utf8),
                keyY.id: Data("private-y".utf8)
            ],
            scope: .iCloud,
            in: fixture.credentialStore
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)

        try fixture.manager.deleteStoredSSHKey(keyX.id)
        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        let cloudEntries = try loadSSHLibrary(scope: .iCloud, from: fixture.credentialStore)
        #expect(!cloudEntries.contains(where: { $0.id == keyX.id }))
        #expect(cloudEntries.contains(where: { $0.id == keyY.id }))
        #expect(
            try fixture.credentialStore.get(
                "sshkey.\(keyY.id.uuidString).data",
                scope: .iCloud
            ) == Data("private-y".utf8)
        )
    }

    @Test
    func newOfflineSSHKeyMergesIntoTheCurrentCloudIndex() throws {
        let fixture = Fixture(syncEnabled: false)
        let cloudKey = SSHKeyEntry(id: UUID(), name: "Cloud key", hasPassphrase: false)
        try storeSSHLibrary(
            entries: [cloudKey],
            privateKeys: [cloudKey.id: Data("cloud-private".utf8)],
            scope: .iCloud,
            in: fixture.credentialStore
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        let localKey = try fixture.manager.storeSSHKeyEntry(
            name: "Local key",
            privateKey: Data("local-private".utf8),
            passphrase: nil
        )

        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        let cloudEntries = try loadSSHLibrary(scope: .iCloud, from: fixture.credentialStore)
        #expect(cloudEntries.contains(where: { $0.id == cloudKey.id }))
        #expect(cloudEntries.contains(where: { $0.id == localKey.id }))
    }

    @Test
    func newerCloudSSHKeyMetadataWinsOverAnOlderOfflineRename() throws {
        let fixture = Fixture(syncEnabled: false)
        let keyID = UUID()
        let original = SSHKeyEntry(
            id: keyID,
            name: "Original",
            hasPassphrase: false,
            createdAt: .distantPast
        )
        try storeSSHLibrary(
            entries: [original],
            privateKeys: [keyID: Data("private".utf8)],
            scope: .iCloud,
            in: fixture.credentialStore
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        try fixture.manager.updateStoredSSHKeyName(keyID, name: "Offline rename")

        let newerCloudEntry = SSHKeyEntry(
            id: keyID,
            name: "Newer cloud name",
            hasPassphrase: false,
            createdAt: .distantPast,
            updatedAt: .distantFuture
        )
        try storeSSHLibrary(
            entries: [newerCloudEntry],
            privateKeys: [keyID: Data("newer-private".utf8)],
            scope: .iCloud,
            in: fixture.credentialStore
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        let cloudEntries = try loadSSHLibrary(scope: .iCloud, from: fixture.credentialStore)
        #expect(cloudEntries.first?.name == "Newer cloud name")
        #expect(
            try fixture.credentialStore.get(
                "sshkey.\(keyID.uuidString).data",
                scope: .iCloud
            ) == Data("newer-private".utf8)
        )
    }

    @Test
    func newerCloudSSHKeyUpdateWinsOverAnOlderOfflineDeletion() throws {
        let fixture = Fixture(syncEnabled: false)
        let keyID = UUID()
        let original = SSHKeyEntry(
            id: keyID,
            name: "Original",
            hasPassphrase: false,
            createdAt: .distantPast
        )
        try storeSSHLibrary(
            entries: [original],
            privateKeys: [keyID: Data("private".utf8)],
            scope: .iCloud,
            in: fixture.credentialStore
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        try fixture.manager.deleteStoredSSHKey(keyID)

        let newerCloudEntry = SSHKeyEntry(
            id: keyID,
            name: "Restored remotely",
            hasPassphrase: false,
            createdAt: .distantPast,
            updatedAt: .distantFuture
        )
        try storeSSHLibrary(
            entries: [newerCloudEntry],
            privateKeys: [keyID: Data("newer-private".utf8)],
            scope: .iCloud,
            in: fixture.credentialStore
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        let cloudEntries = try loadSSHLibrary(scope: .iCloud, from: fixture.credentialStore)
        #expect(cloudEntries.first?.name == "Restored remotely")
        #expect(
            try fixture.credentialStore.get(
                "sshkey.\(keyID.uuidString).data",
                scope: .iCloud
            ) == Data("newer-private".utf8)
        )
    }

    @Test
    func failedOfflineDeletionRemainsPendingUntilCleanupSucceeds() throws {
        let fixture = Fixture(syncEnabled: false)
        let server = makeServer(connectionMode: .standard, authMethod: .password)
        let passwordKey = "server.\(server.id.uuidString).password"
        let bindingKey = "server.\(server.id.uuidString).credential-binding.v1"
        let binding = try JSONEncoder().encode(ServerCredentialBinding(server: server))
        try fixture.credentialStore.set(Data("P1".utf8), forKey: passwordKey, scope: .iCloud)
        try fixture.credentialStore.set(binding, forKey: bindingKey, scope: .iCloud)
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)
        fixture.backing.failDeletes(
            from: .iCloud,
            service: KeychainManager.credentialService,
            key: passwordKey
        )

        #expect(throws: InMemoryKeychainStoreBacking.Failure.deleteRejected) {
            try fixture.manager.deleteCredentials(for: server.id)
        }
        #expect(fixture.offlineChanges.change(for: .server(server.id)) == .deleted)

        fixture.backing.allowDeletes(
            from: .iCloud,
            service: KeychainManager.credentialService,
            key: passwordKey
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        #expect(try fixture.credentialStore.get(passwordKey, scope: .iCloud) == nil)
        #expect(try fixture.credentialStore.get(bindingKey, scope: .iCloud) == nil)
        #expect(fixture.offlineChanges.change(for: .server(server.id)) == nil)
        #expect(!fixture.offlineChanges.isTrackingOfflineChanges)
    }
}
