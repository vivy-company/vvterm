import Foundation
import os.log

// MARK: - Keychain Manager

@MainActor
final class KeychainManager {
    nonisolated static let credentialService = "app.vivy.vvterm"
    nonisolated static let cloudflareTokenService = "app.vivy.vvterm.cloudflare.tokens"
    nonisolated static let iCloudMigrationKey = "vvterm.keychain.iCloudMigration.v1"

    static let shared = KeychainManager(performsInitialMigration: true)

    let store: KeychainStore
    let cloudflareTokenStore: KeychainStore
    let isSyncEnabled: @Sendable () -> Bool
    let persistSyncEnabled: @Sendable (Bool) throws -> Void
    let offlineChanges: CredentialOfflineChangeStore
    let credentialOfflineWrites: CredentialOfflineWriteTransaction
    let oauthOfflineWrites: CredentialOfflineWriteTransaction
    let logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "Keychain")

    struct CredentialBundle: Codable, Equatable {
        let serverID: UUID
        let binding: ServerCredentialBinding
        let password: String?
        let privateKey: Data?
        let publicKey: Data?
        let passphrase: String?
        let cloudflareClientID: String?
        let cloudflareClientSecret: String?

        init(credentials: ServerCredentials, server: Server) {
            serverID = server.id
            binding = ServerCredentialBinding(server: server)
            password = credentials.password
            privateKey = credentials.privateKey
            publicKey = credentials.publicKey
            passphrase = credentials.passphrase
            cloudflareClientID = credentials.cloudflareClientID
            cloudflareClientSecret = credentials.cloudflareClientSecret
        }
    }

    struct StagedServerCredentialTransaction: Codable {
        struct Previous: Codable {
            let bundle: CredentialBundle
            let scope: KeychainStorageScope
        }

        let previous: Previous?
        let replacement: CredentialBundle
        let replacementScope: KeychainStorageScope
    }

    let sshKeysIndexKey = "vvterm.sshkeys.index"

    init(
        store: KeychainStore = KeychainStore(service: credentialService),
        cloudflareTokenStore: KeychainStore = KeychainStore(
            service: cloudflareTokenService
        ),
        isSyncEnabled: @escaping @Sendable () -> Bool = { SyncSettings.isEnabled },
        persistSyncEnabled: @escaping @Sendable (Bool) throws -> Void = {
            try SyncSettings.persistEnabled($0)
        },
        offlineChanges: CredentialOfflineChangeStore = .shared,
        performsInitialMigration: Bool = false
    ) {
        self.store = store
        self.cloudflareTokenStore = cloudflareTokenStore
        self.isSyncEnabled = isSyncEnabled
        self.persistSyncEnabled = persistSyncEnabled
        self.offlineChanges = offlineChanges
        credentialOfflineWrites = CredentialOfflineWriteTransaction(
            store: store,
            offlineChanges: offlineChanges
        )
        oauthOfflineWrites = CredentialOfflineWriteTransaction(
            store: cloudflareTokenStore,
            offlineChanges: offlineChanges
        )
        if performsInitialMigration,
           shouldResumeCredentialStorageOnLaunch {
            do {
                try resumeCredentialStorageOnLaunch()
                if isSyncEnabled(), !offlineChanges.isTrackingOfflineChanges {
                    UserDefaults.standard.set(true, forKey: Self.iCloudMigrationKey)
                }
            } catch {
                logger.error("Could not prepare credential sync: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Password Operations

    func storePassword(
        for serverId: UUID,
        password: String,
        scope: KeychainStorageScope
    ) throws {
        let key = passwordKey(for: serverId)
        guard let data = password.data(using: .utf8) else {
            throw KeychainError.encodingFailed
        }
        try store.set(data, forKey: key, scope: scope)
        logger.info("Stored password for server \(serverId.uuidString)")
    }

    func getPassword(
        for serverId: UUID,
        scope: KeychainStorageScope
    ) throws -> String? {
        let key = passwordKey(for: serverId)

        // Try store first
        if let data = try store.get(key, scope: scope) {
            guard let password = String(data: data, encoding: .utf8) else {
                throw KeychainError.decodingFailed
            }
            return password
        }

        return nil
    }

    // MARK: - SSH Key Operations

    func storeSSHKey(
        for serverId: UUID,
        privateKey: Data,
        passphrase: String?,
        publicKey: Data? = nil,
        scope: KeychainStorageScope
    ) throws {
        let keyKey = sshKeyKey(for: serverId)
        try store.set(privateKey, forKey: keyKey, scope: scope)

        if let passphrase = passphrase {
            let passphraseKey = sshPassphraseKey(for: serverId)
            guard let passphraseData = passphrase.data(using: .utf8) else {
                throw KeychainError.encodingFailed
            }
            try store.set(passphraseData, forKey: passphraseKey, scope: scope)
        }

        let publicKeyKey = sshPublicKeyKey(for: serverId)
        if let publicKey, !publicKey.isEmpty {
            try store.set(publicKey, forKey: publicKeyKey, scope: scope)
        } else {
            try? store.delete(publicKeyKey, scope: scope)
        }

        logger.info("Stored SSH key for server \(serverId.uuidString)")
    }

    func getSSHKey(
        for serverId: UUID,
        scope: KeychainStorageScope
    ) throws -> (key: Data, passphrase: String?, publicKey: Data?)? {
        let keyKey = sshKeyKey(for: serverId)
        let passphraseKey = sshPassphraseKey(for: serverId)
        let publicKeyKey = sshPublicKeyKey(for: serverId)

        // Try store first
        if let keyData = try store.get(keyKey, scope: scope) {
            var passphrase: String? = nil
            if let passphraseData = try store.get(passphraseKey, scope: scope) {
                passphrase = String(data: passphraseData, encoding: .utf8)
            }
            let publicKeyData = try store.get(publicKeyKey, scope: scope)
            return (key: keyData, passphrase: passphrase, publicKey: publicKeyData)
        }

        return nil
    }

    // MARK: - Full Credentials

    func getCredentials(for server: Server) throws -> ServerCredentials {
        var credentials = ServerCredentials(
            serverId: server.id,
            credentialBinding: ServerCredentialBinding(server: server)
        )

        logger.info("Getting credentials for server \(server.id.uuidString), authMethod: \(String(describing: server.authMethod))")

        if !server.connectionMode.usesSSHCredentials {
            logger.info("Server \(server.id.uuidString) needs no SSH credentials")
            return credentials
        }

        let resolution = try credentialStorageResolution(for: server)
        let scope = resolution?.scope ?? preferredStorageScope
        if resolution?.bindingMatches == false {
            try bindCredentials(to: server, scope: scope)
        }

        switch server.authMethod {
        case .password:
            credentials.password = try getPassword(for: server.id, scope: scope)
            logger.info("Password retrieved: \(credentials.password != nil)")
        case .sshKey:
            if let sshData = try getSSHKey(for: server.id, scope: scope) {
                credentials.privateKey = sshData.key
                credentials.publicKey = sshData.publicKey
            }
        case .sshKeyWithPassphrase:
            if let sshData = try getSSHKey(for: server.id, scope: scope) {
                credentials.privateKey = sshData.key
                credentials.passphrase = sshData.passphrase
                credentials.publicKey = sshData.publicKey
            }
        }

        if server.connectionMode == .cloudflare, server.cloudflareAccessMode == .serviceToken,
           let cloudflareToken = try getCloudflareServiceToken(
               for: server.id,
               scope: scope
           ) {
            credentials.cloudflareClientID = cloudflareToken.clientID
            credentials.cloudflareClientSecret = cloudflareToken.clientSecret
        }

        return credentials
    }

    func storeCredentials(_ credentials: ServerCredentials, for server: Server) throws {
        guard credentials.serverId == server.id else {
            throw KeychainError.credentialServerMismatch
        }

        let scope = preferredStorageScope
        if server.connectionMode.usesSSHCredentials {
            switch server.authMethod {
            case .password:
                if let password = credentials.password {
                    try storePassword(
                        for: server.id,
                        password: password,
                        scope: scope
                    )
                }
            case .sshKey, .sshKeyWithPassphrase:
                if let privateKey = credentials.privateKey {
                    try storeSSHKey(
                        for: server.id,
                        privateKey: privateKey,
                        passphrase: credentials.passphrase,
                        publicKey: credentials.publicKey,
                        scope: scope
                    )
                }
            }
        }

        if server.connectionMode == .cloudflare,
           server.cloudflareAccessMode == .serviceToken,
           let clientID = credentials.cloudflareClientID,
           let clientSecret = credentials.cloudflareClientSecret {
            try storeCloudflareServiceToken(
                for: server.id,
                clientID: clientID,
                clientSecret: clientSecret,
                scope: scope
            )
        } else {
            try deleteCloudflareServiceToken(
                for: server.id,
                scopes: [scope]
            )
        }

        try bindCredentials(to: server, scope: scope)
        if !isSyncEnabled() {
            try offlineChanges.record(.updated, for: .server(server.id))
        }
    }
}
