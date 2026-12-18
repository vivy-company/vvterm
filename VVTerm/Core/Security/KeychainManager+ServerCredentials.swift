import Foundation
import os.log

/// The temporary item is absent before the commit has written any credentials.
nonisolated struct MissingStagedServerCredentials: LocalizedError {
    var errorDescription: String? { KeychainError.itemNotFound.errorDescription }
}

extension KeychainManager {
    func prepareServerCredentialTransaction(
        id: UUID,
        previousServer: Server?,
        server: Server,
        credentials: ServerCredentials
    ) throws {
        guard credentials.serverId == server.id else {
            throw KeychainError.credentialServerMismatch
        }

        let previous: StagedServerCredentialTransaction.Previous?
        if let previousServer,
           let resolution = try credentialStorageResolution(for: previousServer) {
            previous = StagedServerCredentialTransaction.Previous(
                bundle: try credentialBundle(
                    for: previousServer,
                    scope: resolution.scope
                ),
                scope: resolution.scope
            )
        } else {
            previous = nil
        }

        let staged = StagedServerCredentialTransaction(
            previous: previous,
            replacement: CredentialBundle(credentials: credentials, server: server),
            replacementScope: preferredStorageScope
        )
        let data = try JSONEncoder().encode(staged)
        let key = serverCredentialTransactionKey(id)
        try store.set(data, forKey: key, scope: .deviceOnly)
        guard try store.get(key, scope: .deviceOnly) == data else {
            throw KeychainError.encodingFailed
        }
    }

    func commitServerCredentialTransaction(
        id: UUID,
        previousServer: Server?,
        server: Server
    ) throws {
        let key = serverCredentialTransactionKey(id)
        guard let data = try store.get(key, scope: .deviceOnly) else {
            // A prior attempt might have installed credentials for a different endpoint.
            // Never restore the old endpoint over those credentials.
            if let previousServer,
               ServerCredentialBinding(server: previousServer) != ServerCredentialBinding(server: server),
               try credentialStorageResolution(for: previousServer)?.bindingMatches == false {
                throw KeychainError.credentialServerMismatch
            }
            throw MissingStagedServerCredentials()
        }
        let staged = try JSONDecoder().decode(
            StagedServerCredentialTransaction.self,
            from: data
        )
        guard staged.replacement.serverID == server.id,
              staged.replacement.binding == ServerCredentialBinding(server: server) else {
            throw KeychainError.credentialServerMismatch
        }

        do {
            try replaceCredentialBundle(
                staged.replacement,
                for: server,
                scope: staged.replacementScope
            )
            if staged.replacementScope == .deviceOnly {
                try offlineChanges.record(.updated, for: .server(server.id))
            }
        } catch {
            do {
                try restoreCredentialBundle(
                    staged.previous,
                    previousServer: previousServer,
                    replacementServerID: server.id,
                    replacementScope: staged.replacementScope
                )
            } catch let rollbackError {
                throw ServerCredentialTransactionCommitError(
                    originalError: error,
                    rollbackError: rollbackError
                )
            }
            throw error
        }
    }

    func discardServerCredentialTransaction(id: UUID) throws {
        let key = serverCredentialTransactionKey(id)
        try store.delete(key, scope: .deviceOnly)
        guard try !store.contains(key, scope: .deviceOnly) else {
            throw KeychainError.itemNotFound
        }
    }

    func hasCredentials(for server: Server) throws -> Bool {
        try credentialStorageResolution(for: server) != nil
    }

    func bindCredentials(
        to server: Server,
        scope: KeychainStorageScope
    ) throws {
        let binding = ServerCredentialBinding(server: server)
        let data = try JSONEncoder().encode(binding)
        try store.set(
            data,
            forKey: credentialBindingKey(for: server.id),
            scope: scope
        )
        logger.info("Bound credentials to server \(server.id.uuidString)")
    }

    // MARK: - Cloudflare Service Token

    func storeCloudflareServiceToken(
        for serverId: UUID,
        clientID: String,
        clientSecret: String,
        scope: KeychainStorageScope
    ) throws {
        let idKey = cloudflareClientIDKey(for: serverId)
        let secretKey = cloudflareClientSecretKey(for: serverId)

        guard let idData = clientID.data(using: .utf8),
              let secretData = clientSecret.data(using: .utf8) else {
            throw KeychainError.encodingFailed
        }

        try store.set(idData, forKey: idKey, scope: scope)
        try store.set(secretData, forKey: secretKey, scope: scope)
        logger.info("Stored Cloudflare service token for server \(serverId.uuidString)")
    }

    func getCloudflareServiceToken(
        for serverId: UUID,
        scope: KeychainStorageScope
    ) throws -> (clientID: String, clientSecret: String)? {
        let idKey = cloudflareClientIDKey(for: serverId)
        let secretKey = cloudflareClientSecretKey(for: serverId)

        guard let idData = try store.get(idKey, scope: scope),
              let secretData = try store.get(secretKey, scope: scope),
              let clientID = String(data: idData, encoding: .utf8),
              let clientSecret = String(data: secretData, encoding: .utf8) else {
            return nil
        }

        return (clientID: clientID, clientSecret: clientSecret)
    }

    func deleteCloudflareServiceToken(
        for serverId: UUID,
        scopes: [KeychainStorageScope]
    ) throws {
        try deleteCredentialKey(cloudflareClientIDKey(for: serverId), scopes: scopes)
        try deleteCredentialKey(cloudflareClientSecretKey(for: serverId), scopes: scopes)
    }

    // MARK: - Delete Operations

    func deleteCredentials(for serverId: UUID) throws {
        if !isSyncEnabled() {
            try offlineChanges.record(.deleted, for: .server(serverId))
        }
        let passwordKey = passwordKey(for: serverId)
        let keyKey = sshKeyKey(for: serverId)
        let passphraseKey = sshPassphraseKey(for: serverId)
        let publicKeyKey = sshPublicKeyKey(for: serverId)
        let cloudflareIDKey = cloudflareClientIDKey(for: serverId)
        let cloudflareSecretKey = cloudflareClientSecretKey(for: serverId)
        let bindingKey = credentialBindingKey(for: serverId)

        for key in [
            passwordKey,
            keyKey,
            passphraseKey,
            publicKeyKey,
            cloudflareIDKey,
            cloudflareSecretKey,
            bindingKey
        ] {
            try deleteCredentialKey(key, scopes: KeychainStorageScope.allCases)
        }

        logger.info("Deleted credentials for server \(serverId.uuidString)")
    }

    // MARK: - Key Generation

    func passwordKey(for serverId: UUID) -> String {
        "server.\(serverId.uuidString).password"
    }

    func sshKeyKey(for serverId: UUID) -> String {
        "server.\(serverId.uuidString).sshkey"
    }

    func sshPassphraseKey(for serverId: UUID) -> String {
        "server.\(serverId.uuidString).passphrase"
    }

    func sshPublicKeyKey(for serverId: UUID) -> String {
        "server.\(serverId.uuidString).publickey"
    }

    private func cloudflareClientIDKey(for serverId: UUID) -> String {
        "server.\(serverId.uuidString).cloudflare.clientid"
    }

    private func cloudflareClientSecretKey(for serverId: UUID) -> String {
        "server.\(serverId.uuidString).cloudflare.clientsecret"
    }

    func credentialBindingKey(for serverId: UUID) -> String {
        "server.\(serverId.uuidString).credential-binding.v1"
    }

    func credentialKeys(for serverId: UUID) -> [String] {
        [
            passwordKey(for: serverId),
            sshKeyKey(for: serverId),
            sshPassphraseKey(for: serverId),
            sshPublicKeyKey(for: serverId),
            cloudflareClientIDKey(for: serverId),
            cloudflareClientSecretKey(for: serverId)
        ]
    }

    func credentialBundleKeys(for serverID: UUID) -> [String] {
        credentialKeys(for: serverID) + [credentialBindingKey(for: serverID)]
    }

    private func serverCredentialTransactionKey(_ id: UUID) -> String {
        "server-credential-transaction.\(id.uuidString).v1"
    }

    private func credentialBundle(
        for server: Server,
        scope: KeychainStorageScope
    ) throws -> CredentialBundle {
        var credentials = ServerCredentials(serverId: server.id)
        credentials.password = try getPassword(for: server.id, scope: scope)
        if let key = try getSSHKey(for: server.id, scope: scope) {
            credentials.privateKey = key.key
            credentials.publicKey = key.publicKey
            credentials.passphrase = key.passphrase
        }
        if let token = try getCloudflareServiceToken(for: server.id, scope: scope) {
            credentials.cloudflareClientID = token.clientID
            credentials.cloudflareClientSecret = token.clientSecret
        }
        return CredentialBundle(credentials: credentials, server: server)
    }

    private func replaceCredentialBundle(
        _ bundle: CredentialBundle,
        for server: Server,
        scope: KeychainStorageScope
    ) throws {
        for key in credentialBundleKeys(for: server.id) {
            try store.delete(key, scope: scope)
        }

        if let password = bundle.password {
            try storePassword(for: server.id, password: password, scope: scope)
        }
        if let privateKey = bundle.privateKey {
            try storeSSHKey(
                for: server.id,
                privateKey: privateKey,
                passphrase: bundle.passphrase,
                publicKey: bundle.publicKey,
                scope: scope
            )
        }
        if let clientID = bundle.cloudflareClientID,
           let clientSecret = bundle.cloudflareClientSecret {
            try storeCloudflareServiceToken(
                for: server.id,
                clientID: clientID,
                clientSecret: clientSecret,
                scope: scope
            )
        }
        try bindCredentials(to: server, scope: scope)

        guard try credentialBundle(for: server, scope: scope) == bundle else {
            throw KeychainError.decodingFailed
        }
    }

    private func restoreCredentialBundle(
        _ previous: StagedServerCredentialTransaction.Previous?,
        previousServer: Server?,
        replacementServerID: UUID,
        replacementScope: KeychainStorageScope
    ) throws {
        for key in credentialBundleKeys(for: replacementServerID) {
            try store.delete(key, scope: replacementScope)
        }
        guard let previous, let previousServer else { return }
        try replaceCredentialBundle(
            previous.bundle,
            for: previousServer,
            scope: previous.scope
        )
    }

    struct CredentialStorageResolution {
        let scope: KeychainStorageScope
        let bindingMatches: Bool
    }

    var preferredStorageScope: KeychainStorageScope {
        isSyncEnabled() ? .iCloud : .deviceOnly
    }

    var readScopes: [KeychainStorageScope] {
        isSyncEnabled() ? [.iCloud, .deviceOnly] : [.deviceOnly]
    }

    func credentialStorageResolution(
        for server: Server
    ) throws -> CredentialStorageResolution? {
        let currentBinding = ServerCredentialBinding(server: server)
        var firstStoredResolution: CredentialStorageResolution?

        for scope in readScopes {
            let hasCredentials = try credentialKeys(for: server.id).contains { key in
                try store.contains(key, scope: scope)
            }
            guard hasCredentials else { continue }

            let storedBinding: ServerCredentialBinding?
            if let data = try store.get(
                credentialBindingKey(for: server.id),
                scope: scope
            ) {
                storedBinding = try? JSONDecoder().decode(
                    ServerCredentialBinding.self,
                    from: data
                )
            } else {
                storedBinding = nil
            }
            let resolution = CredentialStorageResolution(
                scope: scope,
                bindingMatches: storedBinding == currentBinding
            )
            if resolution.bindingMatches {
                return resolution
            }
            if firstStoredResolution == nil {
                firstStoredResolution = resolution
            }
        }

        return firstStoredResolution
    }

    func deleteCredentialKey(
        _ key: String,
        scopes: [KeychainStorageScope]
    ) throws {
        for scope in scopes {
            try store.delete(key, scope: scope)
        }
    }
}
