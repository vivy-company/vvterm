import Foundation
import os.log

extension KeychainManager {
    func deleteCredentialUnit(
        _ unit: CredentialSyncUnit,
        scopes: [KeychainStorageScope]
    ) throws {
        let selectedStore = keychainStore(for: unit)
        for scope in scopes {
            let keys = try credentialKeys(for: unit, store: selectedStore, scope: scope)
            for key in keys {
                try selectedStore.delete(key, scope: scope)
            }
        }
    }

    func keychainStore(for unit: CredentialSyncUnit) -> KeychainStore {
        if case .oauth = unit { return cloudflareTokenStore }
        return store
    }

    func credentialKeys(
        for unit: CredentialSyncUnit,
        store selectedStore: KeychainStore,
        scope: KeychainStorageScope,
        includingOrphans: Bool = true
    ) throws -> [String] {
        switch unit {
        case .server(let id):
            return credentialBundleKeys(for: id).filter {
                (try? selectedStore.contains($0, scope: scope)) == true
            }
        case .sshKey(let id):
            return [storedKeyDataKey(for: id), storedKeyPassphraseKey(for: id)].filter {
                (try? selectedStore.contains($0, scope: scope)) == true
            }
        case .legacySSHLibrary:
            let allKeys = try selectedStore.keys(in: scope)
            guard !includingOrphans,
                  let indexData = try selectedStore.get(sshKeysIndexKey, scope: scope),
                  let entries = try? JSONDecoder().decode([SSHKeyEntry].self, from: indexData) else {
                return allKeys.filter {
                    $0 == sshKeysIndexKey || $0.hasPrefix("sshkey.")
                }
            }
            let selectedKeys = Set(entries.flatMap { entry in
                [storedKeyDataKey(for: entry.id), storedKeyPassphraseKey(for: entry.id)]
            })
            return allKeys.filter { $0 == sshKeysIndexKey || selectedKeys.contains($0) }
        case .oauth(let key):
            return try selectedStore.contains(key, scope: scope) ? [key] : []
        }
    }

    func credentialSyncUnit(forCredentialKey key: String) -> CredentialSyncUnit? {
        if key == sshKeysIndexKey {
            return nil
        }
        if key.hasPrefix("sshkey.") {
            let components = key.split(separator: ".", maxSplits: 2)
            guard components.count == 3,
                  let id = UUID(uuidString: String(components[1])) else {
                return nil
            }
            return .sshKey(id)
        }
        guard key.hasPrefix("server.") else { return nil }
        let components = key.split(separator: ".", maxSplits: 2)
        guard components.count >= 2,
              let id = UUID(uuidString: String(components[1])) else {
            return nil
        }
        return .server(id)
    }

    nonisolated static func isSynchronizableCredentialKey(_ key: String) -> Bool {
        if key == "vvterm.sshkeys.index" {
            return true
        }
        if key.hasPrefix("sshkey.") {
            return key.hasSuffix(".data") || key.hasSuffix(".passphrase")
        }
        guard key.hasPrefix("server.") else { return false }
        return [
            ".password",
            ".sshkey",
            ".passphrase",
            ".publickey",
            ".cloudflare.clientid",
            ".cloudflare.clientsecret",
            ".credential-binding.v1"
        ].contains { key.hasSuffix($0) }
    }

    // MARK: - Reusable SSH Keys (Keychain Library)

    /// Get all stored SSH key entries (metadata only, not the actual keys)
    func getStoredSSHKeys() -> [SSHKeyEntry] {
        for scope in readScopes {
            if let data = try? store.get(sshKeysIndexKey, scope: scope),
               let keys = try? JSONDecoder().decode([SSHKeyEntry].self, from: data) {
                return keys.sorted { $0.createdAt > $1.createdAt }
            }
        }
        return []
    }

    /// Update server copies first so a failed write leaves the library key available for retry.
    /// No credential identity, binding, sync preference or index entry changes.
    func protectLegacySSHKeys() async throws {
        for scope in readScopes {
            guard let index = try store.get(sshKeysIndexKey, scope: scope) else { continue }
            let entries = try JSONDecoder().decode([SSHKeyEntry].self, from: index)
            for entry in entries where entry.hasPassphrase {
                try Task.checkCancellation()
                let key = storedKeyDataKey(for: entry.id)
                let passKey = storedKeyPassphraseKey(for: entry.id)
                guard let type = entry.keyType, type != .composite, let publicKey = entry.publicKey,
                      let privateKey = try store.get(key, scope: scope),
                      let bytes = try store.get(passKey, scope: scope),
                      let passphrase = String(data: bytes, encoding: .utf8), !passphrase.isEmpty else { continue }
                let protected = try await Task.detached(priority: .utility) {
                    try SSHKeyGenerator.protectLegacy(
                        privateKey, type: type, publicKey: publicKey, passphrase: passphrase
                    )
                }.value
                try Task.checkCancellation()
                guard let protected, readScopes.contains(scope),
                      try store.get(key, scope: scope) == privateKey,
                      try store.get(passKey, scope: scope) == bytes else { continue }

                for serverKey in try store.keys(in: scope) where serverKey.hasSuffix(".sshkey") {
                    guard case .server(let id) = credentialSyncUnit(forCredentialKey: serverKey),
                          try store.get(serverKey, scope: scope) == privateKey,
                          try store.get(sshPassphraseKey(for: id), scope: scope) == bytes,
                          let binding = try store.get(credentialBindingKey(for: id), scope: scope),
                          try JSONDecoder().decode(ServerCredentialBinding.self, from: binding)
                            .authMethod == .sshKeyWithPassphrase else { continue }
                    try store.set(protected, forKey: serverKey, scope: scope)
                }
                try store.set(protected, forKey: key, scope: scope)
            }
        }
    }

    /// Save the SSH key index
    private func saveSSHKeysIndex(_ keys: [SSHKeyEntry]) throws {
        let data = try JSONEncoder().encode(keys)
        try store.set(data, forKey: sshKeysIndexKey, scope: preferredStorageScope)
    }

    /// Store a new SSH key in the keychain library
    func storeSSHKeyEntry(
        name: String,
        privateKey: Data,
        passphrase: String?,
        keyType: SSHKeyType? = nil,
        publicKey: String? = nil
    ) throws -> SSHKeyEntry {
        let entry = SSHKeyEntry(
            name: name,
            hasPassphrase: passphrase != nil && !passphrase!.isEmpty,
            createdAt: Date(),
            keyType: keyType,
            publicKey: publicKey
        )

        var keys = getStoredSSHKeys()
        keys.append(entry)
        let indexData = try JSONEncoder().encode(keys)
        if isSyncEnabled() {
            try store.set(
                privateKey,
                forKey: storedKeyDataKey(for: entry.id),
                scope: .iCloud
            )
            if let passphrase, !passphrase.isEmpty,
               let passphraseData = passphrase.data(using: .utf8) {
                try store.set(
                    passphraseData,
                    forKey: storedKeyPassphraseKey(for: entry.id),
                    scope: .iCloud
                )
            }
            try store.set(indexData, forKey: sshKeysIndexKey, scope: .iCloud)
        } else {
            let passphraseData = passphrase
                .flatMap { $0.isEmpty ? nil : $0.data(using: .utf8) }
            try credentialOfflineWrites.commitUpdate(
                for: .sshKey(entry.id),
                operations: [
                    .init(targetKey: storedKeyDataKey(for: entry.id), value: privateKey),
                    .init(
                        targetKey: storedKeyPassphraseKey(for: entry.id),
                        value: passphraseData
                    ),
                    .init(targetKey: sshKeysIndexKey, value: indexData)
                ]
            )
        }

        logger.info("Stored SSH key '\(name)' in keychain library")
        return entry
    }

    /// Get the actual key data for a stored SSH key
    func getStoredSSHKeyData(for keyId: UUID) throws -> (key: Data, passphrase: String?)? {
        var storedScope: KeychainStorageScope?
        var storedKeyData: Data?
        for scope in readScopes {
            if let keyData = try store.get(storedKeyDataKey(for: keyId), scope: scope) {
                storedScope = scope
                storedKeyData = keyData
                break
            }
        }
        guard let scope = storedScope, let keyData = storedKeyData else { return nil }

        var passphrase: String? = nil
        if let passphraseData = try store.get(
            storedKeyPassphraseKey(for: keyId),
            scope: scope
        ) {
            passphrase = String(data: passphraseData, encoding: .utf8)
        }

        return (key: keyData, passphrase: passphrase)
    }

    /// Delete a stored SSH key from the library
    func deleteStoredSSHKey(_ keyId: UUID) throws {
        if !isSyncEnabled() {
            try offlineChanges.record(.deleted, for: .sshKey(keyId))
        }
        var keys = getStoredSSHKeys()
        keys.removeAll { $0.id == keyId }
        try saveSSHKeysIndex(keys)

        // Delete key data
        try deleteCredentialKey(
            storedKeyDataKey(for: keyId),
            scopes: KeychainStorageScope.allCases
        )
        try deleteCredentialKey(
            storedKeyPassphraseKey(for: keyId),
            scopes: KeychainStorageScope.allCases
        )

        logger.info("Deleted SSH key \(keyId.uuidString) from keychain library")
    }

    /// Update a stored SSH key's name
    func updateStoredSSHKeyName(_ keyId: UUID, name: String) throws {
        var keys = getStoredSSHKeys()
        guard let index = keys.firstIndex(where: { $0.id == keyId }) else {
            throw KeychainError.itemNotFound
        }
        keys[index].name = name
        keys[index].updatedAt = Date()
        let indexData = try JSONEncoder().encode(keys)
        if isSyncEnabled() {
            try store.set(indexData, forKey: sshKeysIndexKey, scope: .iCloud)
        } else {
            try credentialOfflineWrites.commitUpdate(
                for: .sshKey(keyId),
                operations: [.init(targetKey: sshKeysIndexKey, value: indexData)]
            )
        }
        logger.info("Updated SSH key name to '\(name)'")
    }

    func storedKeyDataKey(for keyId: UUID) -> String {
        "sshkey.\(keyId.uuidString).data"
    }

    func storedKeyPassphraseKey(for keyId: UUID) -> String {
        "sshkey.\(keyId.uuidString).passphrase"
    }
}

nonisolated struct ServerCredentialTransactionCommitError: Error, Sendable {
    let originalErrorDescription: String
    let rollbackErrorDescription: String

    init(originalError: Error, rollbackError: Error) {
        originalErrorDescription = String(describing: originalError)
        rollbackErrorDescription = String(describing: rollbackError)
    }
}

// KeychainError is defined in KeychainStore.swift
// ServerCredentials is defined in Server.swift
