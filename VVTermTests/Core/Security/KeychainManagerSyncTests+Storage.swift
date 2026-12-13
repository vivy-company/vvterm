import Foundation
import Testing
@testable import VVTerm

extension KeychainManagerSyncTests {
    @Test
    func synchronizedWritesIncludeBindingsAndAllServerCredentialFields() throws {
        let fixture = Fixture(syncEnabled: true)
        let passwordServer = makeServer(
            connectionMode: .standard,
            authMethod: .password
        )
        try fixture.manager.storeCredentials(
            ServerCredentials(serverId: passwordServer.id, password: "password"),
            for: passwordServer
        )
        let server = makeServer(
            connectionMode: .cloudflare,
            authMethod: .sshKeyWithPassphrase
        )
        let credentials = ServerCredentials(
            serverId: server.id,
            privateKey: Data("private".utf8),
            publicKey: Data("public".utf8),
            passphrase: "passphrase",
            cloudflareClientID: "client-id",
            cloudflareClientSecret: "client-secret"
        )

        try fixture.manager.storeCredentials(credentials, for: server)
        let reusableKey = try fixture.manager.storeSSHKeyEntry(
            name: "Reusable",
            privateKey: Data("library-private".utf8),
            passphrase: "library-passphrase"
        )

        let prefix = "server.\(server.id.uuidString)"
        for key in [
            "server.\(passwordServer.id.uuidString).password",
            "server.\(passwordServer.id.uuidString).credential-binding.v1",
            "\(prefix).sshkey",
            "\(prefix).passphrase",
            "\(prefix).publickey",
            "\(prefix).cloudflare.clientid",
            "\(prefix).cloudflare.clientsecret",
            "\(prefix).credential-binding.v1",
            "vvterm.sshkeys.index",
            "sshkey.\(reusableKey.id.uuidString).data",
            "sshkey.\(reusableKey.id.uuidString).passphrase"
        ] {
            #expect(try fixture.credentialStore.contains(key, scope: .iCloud))
            #expect(!(try fixture.credentialStore.contains(key, scope: .deviceOnly)))
        }
    }

    @Test
    func loadingCredentialsAutomaticallyRebindsThemToTheCurrentServerEndpoint() throws {
        let fixture = Fixture(syncEnabled: true)
        let originalServer = makeServer(connectionMode: .standard, authMethod: .password)
        var server = originalServer
        server.host = "changed.example.com"
        let prefix = "server.\(server.id.uuidString)"
        try fixture.credentialStore.set(
            Data("cloud-password".utf8),
            forKey: "\(prefix).password",
            scope: .iCloud
        )
        try fixture.credentialStore.set(
            try JSONEncoder().encode(ServerCredentialBinding(server: originalServer)),
            forKey: "\(prefix).credential-binding.v1",
            scope: .iCloud
        )

        let credentials = try fixture.manager.getCredentials(for: server)

        #expect(credentials.password == "cloud-password")
        #expect(credentials.credentialBinding == ServerCredentialBinding(server: server))
        let storedBindingData = try fixture.credentialStore.get(
            "\(prefix).credential-binding.v1",
            scope: .iCloud
        )
        let boundData = try #require(storedBindingData)
        #expect(
            try JSONDecoder().decode(ServerCredentialBinding.self, from: boundData)
                == ServerCredentialBinding(server: server)
        )
    }

    @Test
    func differentServerUUIDDoesNotInheritCredentialsFromAnEquivalentServer() throws {
        let fixture = Fixture(syncEnabled: true)
        let original = makeServer(connectionMode: .standard, authMethod: .password)
        let duplicate = makeServer(connectionMode: .standard, authMethod: .password)
        try fixture.manager.storeCredentials(
            ServerCredentials(serverId: original.id, password: "original-password"),
            for: original
        )

        let duplicateCredentials = try fixture.manager.getCredentials(for: duplicate)

        #expect(original.id != duplicate.id)
        #expect(duplicateCredentials.password == nil)
        #expect(!(try fixture.manager.hasCredentials(for: duplicate)))
    }

    @Test
    func oauthTokenWritesUseTheSelectedSyncScope() async throws {
        let backing = InMemoryKeychainStoreBacking()
        let store = KeychainStore(
            service: KeychainManager.cloudflareTokenService,
            backing: backing
        )
        let syncedAdapter = CloudflareTokenStoreAdapter(
            store: store,
            isSyncEnabled: { true }
        )
        try await syncedAdapter.writeToken("cloud-token", for: "cloud")

        let localAdapter = CloudflareTokenStoreAdapter(
            store: store,
            isSyncEnabled: { false }
        )
        try await localAdapter.writeToken("local-token", for: "local")

        #expect(try store.getString("oauth.cloud", scope: .iCloud) == "cloud-token")
        #expect(
            try store.getString("oauth.local", scope: .deviceOnly) == "local-token"
        )
    }

    @Test
    func offlineOAuthDeletionRemainsDeletedAfterEnable() async throws {
        let fixture = Fixture(syncEnabled: false)
        let adapter = CloudflareTokenStoreAdapter(
            store: fixture.oauthStore,
            isSyncEnabled: { false },
            offlineChanges: fixture.offlineChanges
        )
        try fixture.oauthStore.setString(
            "cloud-token",
            forKey: "oauth.example",
            scope: .iCloud
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: false)

        try await adapter.removeToken(for: "example")
        try fixture.oauthStore.setString(
            "stale-token",
            forKey: "oauth.example",
            scope: .iCloud
        )
        try fixture.manager.synchronizeCredentialStorage(isEnabled: true)

        #expect(try fixture.oauthStore.getString("oauth.example", scope: .iCloud) == nil)
        #expect(try fixture.oauthStore.getString("oauth.example", scope: .deviceOnly) == nil)
    }

    @MainActor
    final class Fixture {
        let backing = InMemoryKeychainStoreBacking()
        let credentialStore: KeychainStore
        let oauthStore: KeychainStore
        let offlineChanges: CredentialOfflineChangeStore
        let manager: KeychainManager
        let defaults: UserDefaults
        let syncState: KeychainSyncEnabledState

        init(syncEnabled: Bool, defaults providedDefaults: UserDefaults? = nil) {
            if let providedDefaults {
                defaults = providedDefaults
            } else {
                let suiteName = "KeychainManagerSyncTests.\(UUID().uuidString)"
                defaults = UserDefaults(suiteName: suiteName)!
                defaults.removePersistentDomain(forName: suiteName)
            }
            offlineChanges = CredentialOfflineChangeStore(defaults: defaults)
            syncState = KeychainSyncEnabledState(syncEnabled)
            credentialStore = KeychainStore(
                service: KeychainManager.credentialService,
                backing: backing
            )
            oauthStore = KeychainStore(
                service: KeychainManager.cloudflareTokenService,
                backing: backing
            )
            manager = KeychainManager(
                store: credentialStore,
                cloudflareTokenStore: oauthStore,
                isSyncEnabled: { [syncState] in syncState.value },
                persistSyncEnabled: { [syncState] in syncState.value = $0 },
                offlineChanges: offlineChanges
            )
        }

        func makeRelaunchedManager(
            performsInitialMigration: Bool = false
        ) -> KeychainManager {
            KeychainManager(
                store: credentialStore,
                cloudflareTokenStore: oauthStore,
                isSyncEnabled: { [syncState] in syncState.value },
                persistSyncEnabled: { [syncState] in syncState.value = $0 },
                offlineChanges: CredentialOfflineChangeStore(defaults: defaults),
                performsInitialMigration: performsInitialMigration
            )
        }
    }

    func makeServer(
        connectionMode: SSHConnectionMode,
        authMethod: AuthMethod
    ) -> Server {
        Server(
            workspaceId: UUID(),
            name: "Server",
            host: "example.com",
            port: 22,
            username: "root",
            connectionMode: connectionMode,
            authMethod: authMethod,
            cloudflareAccessMode: connectionMode == .cloudflare ? .serviceToken : nil,
            cloudflareTeamDomainOverride: connectionMode == .cloudflare
                ? "team.cloudflareaccess.com"
                : nil,
            cloudflareAppDomainOverride: connectionMode == .cloudflare
                ? "app.example.com"
                : nil
        )
    }

    func storeSSHLibrary(
        entries: [SSHKeyEntry],
        privateKeys: [UUID: Data],
        scope: KeychainStorageScope,
        in store: KeychainStore
    ) throws {
        try store.set(
            try JSONEncoder().encode(entries),
            forKey: "vvterm.sshkeys.index",
            scope: scope
        )
        for (id, privateKey) in privateKeys {
            try store.set(
                privateKey,
                forKey: "sshkey.\(id.uuidString).data",
                scope: scope
            )
        }
    }

    func loadSSHLibrary(
        scope: KeychainStorageScope,
        from store: KeychainStore
    ) throws -> [SSHKeyEntry] {
        let storedData = try store.get("vvterm.sshkeys.index", scope: scope)
        let data = try #require(storedData)
        return try JSONDecoder().decode([SSHKeyEntry].self, from: data)
    }
}

final class KeychainSyncEnabledState: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Bool

    init(_ value: Bool) {
        storedValue = value
    }

    var value: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedValue
        }
        set {
            lock.lock()
            storedValue = newValue
            lock.unlock()
        }
    }
}

final class CredentialStateWriteRejectingUserDefaults: UserDefaults {
    var rejectCredentialStateWrites = false

    override func set(_ value: Any?, forKey defaultName: String) {
        guard !rejectCredentialStateWrites
                || defaultName != "vvterm.keychain.offlineReconciliation.v3" else {
            return
        }
        super.set(value, forKey: defaultName)
    }
}
