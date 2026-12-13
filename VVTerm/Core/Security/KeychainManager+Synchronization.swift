import Foundation
import os.log

extension KeychainManager {
    func synchronizeCredentialStorage(isEnabled: Bool) throws {
        try credentialOfflineWrites.resumePendingWrite()
        try oauthOfflineWrites.resumePendingWrite()
        if isEnabled {
            if offlineChanges.reconciliationPhase == .preparingOfflineSnapshot {
                try prepareOfflineCredentialSnapshot()
            }
            if offlineChanges.requiresSyncDisableCommit {
                try persistSyncEnabled(false)
                try offlineChanges.finishSyncDisableCommit()
            }
            try applyOfflineCredentialChangesToCloud()
            try persistSyncEnabled(true)
            if offlineChanges.reconciliationPhase == .localCleanup {
                do {
                    try finishLocalCredentialCleanup()
                } catch {
                    logger.error(
                        "Credential sync is active, but local credential cleanup remains pending: \(error.localizedDescription)"
                    )
                }
            }
        } else {
            try prepareOfflineCredentialSnapshot()
            try persistSyncEnabled(false)
            if offlineChanges.requiresSyncDisableCommit {
                do {
                    try offlineChanges.finishSyncDisableCommit()
                } catch {
                    logger.error(
                        "Credential snapshot is active, but its transition marker remains pending: \(error.localizedDescription)"
                    )
                }
            }
        }
        logger.info(
            "Prepared credential storage for iCloud sync enabled=\(isEnabled)"
        )
    }

    func handleSyncToggle(isEnabled: Bool) throws {
        try synchronizeCredentialStorage(isEnabled: isEnabled)
        if isEnabled {
            UserDefaults.standard.set(true, forKey: Self.iCloudMigrationKey)
        }
    }

    var hasPendingCredentialSyncWork: Bool {
        shouldResumeCredentialStorageOnLaunch
    }

    func removeCredentialsFromICloud() throws {
        guard !isSyncEnabled() else {
            throw CredentialSyncError.syncMustBeDisabled
        }

        try synchronizeCredentialStorage(isEnabled: false)
        let credentialKeys = try store.keys(in: .deviceOnly).filter(Self.isSynchronizableCredentialKey)
        let oauthKeys = try cloudflareTokenStore.keys(in: .deviceOnly).filter { $0.hasPrefix("oauth.") }
        var units = Set(credentialKeys.compactMap(credentialSyncUnit(forCredentialKey:)))
        units.formUnion(oauthKeys.map(CredentialSyncUnit.oauth))

        // A later re-enable must restore every local credential. Persist that
        // intent before removing any iCloud Keychain item.
        try offlineChanges.recordCloudRemovalRestoreIntent(for: units)
        try store.deleteAll(in: .iCloud, where: Self.isSynchronizableCredentialKey)
        try cloudflareTokenStore.deleteAll(in: .iCloud, where: { $0.hasPrefix("oauth.") })
    }

    private func prepareOfflineCredentialSnapshot() throws {
        switch offlineChanges.reconciliationPhase {
        case .remoteChanges:
            return
        case .localCleanup:
            try offlineChanges.beginOfflineSnapshotPreparation()
        case .preparingOfflineSnapshot:
            break
        case nil:
            try offlineChanges.beginOfflineSnapshotPreparation()
        }

        let credentialKeys = try replaceDeviceSnapshot(
            in: store,
            where: Self.isSynchronizableCredentialKey
        )
        let oauthKeys = try replaceDeviceSnapshot(
            in: cloudflareTokenStore,
            where: { $0.hasPrefix("oauth.") }
        )
        var units = Set(
            credentialKeys.compactMap(credentialSyncUnit(forCredentialKey:))
        )
        units.formUnion(
            oauthKeys.map(CredentialSyncUnit.oauth)
        )
        try offlineChanges.completeOfflineSnapshot(
            changes: Dictionary(uniqueKeysWithValues: units.map { ($0, .unchanged) })
        )
    }

    private func replaceDeviceSnapshot(
        in selectedStore: KeychainStore,
        where shouldCopy: (String) -> Bool
    ) throws -> [String] {
        let sourceKeys = try selectedStore.keys(in: .iCloud).filter(shouldCopy)
        let snapshot = try Dictionary(uniqueKeysWithValues: sourceKeys.map { key in
            guard let value = try selectedStore.get(key, scope: .iCloud) else {
                throw KeychainError.itemNotFound
            }
            return (key, value)
        })

        for key in sourceKeys {
            guard let value = snapshot[key] else { throw KeychainError.itemNotFound }
            try selectedStore.set(value, forKey: key, scope: .deviceOnly)
            guard try selectedStore.get(key, scope: .deviceOnly) == value else {
                throw KeychainError.copyVerificationFailed
            }
        }

        let expectedKeys = Set(sourceKeys)
        for key in try selectedStore.keys(in: .deviceOnly)
            where shouldCopy(key) && !expectedKeys.contains(key) {
            try selectedStore.delete(key, scope: .deviceOnly)
        }

        let finalKeys = try selectedStore.keys(in: .deviceOnly).filter(shouldCopy)
        guard Set(finalKeys) == expectedKeys else {
            throw KeychainError.copyVerificationFailed
        }
        for key in sourceKeys where try selectedStore.get(key, scope: .deviceOnly) != snapshot[key] {
            throw KeychainError.copyVerificationFailed
        }
        return sourceKeys
    }

    var shouldResumeCredentialStorageOnLaunch: Bool {
        credentialOfflineWrites.hasPendingWrite
            || oauthOfflineWrites.hasPendingWrite
            || offlineChanges.reconciliationPhase == .preparingOfflineSnapshot
            || offlineChanges.requiresSyncDisableCommit
            || offlineChanges.reconciliationPhase == .localCleanup
            || (isSyncEnabled()
                && (offlineChanges.isTrackingOfflineChanges
                    || !UserDefaults.standard.bool(forKey: Self.iCloudMigrationKey)))
    }

    func resumeCredentialStorageOnLaunch() throws {
        try credentialOfflineWrites.resumePendingWrite()
        try oauthOfflineWrites.resumePendingWrite()

        if offlineChanges.reconciliationPhase == .preparingOfflineSnapshot {
            try prepareOfflineCredentialSnapshot()
        }
        if offlineChanges.requiresSyncDisableCommit {
            try persistSyncEnabled(false)
            try offlineChanges.finishSyncDisableCommit()
            return
        }
        if offlineChanges.reconciliationPhase == .localCleanup, !isSyncEnabled() {
            try synchronizeCredentialStorage(isEnabled: false)
            return
        }
        if isSyncEnabled() {
            try synchronizeCredentialStorage(isEnabled: true)
        }
    }

    private func applyOfflineCredentialChangesToCloud() throws {
        if offlineChanges.reconciliationPhase == nil {
            let existingChanges = offlineChanges.snapshot()
            var units = Set(existingChanges.keys)
            for key in try store.keys(in: .deviceOnly) where Self.isSynchronizableCredentialKey(key) {
                if let unit = credentialSyncUnit(forCredentialKey: key) {
                    units.insert(unit)
                }
            }
            for key in try cloudflareTokenStore.keys(in: .deviceOnly) where key.hasPrefix("oauth.") {
                units.insert(.oauth(key))
            }
            guard !units.isEmpty else { return }
            try offlineChanges.beginOfflineTracking(
                changes: Dictionary(
                    uniqueKeysWithValues: units.map { unit in
                        (unit, existingChanges[unit] ?? .updated)
                    }
                )
            )
        }

        if offlineChanges.reconciliationPhase == .remoteChanges {
            var units = Set(offlineChanges.snapshot().keys)
            for key in try store.keys(in: .deviceOnly) where Self.isSynchronizableCredentialKey(key) {
                if let unit = credentialSyncUnit(forCredentialKey: key) {
                    units.insert(unit)
                }
            }
            for key in try cloudflareTokenStore.keys(in: .deviceOnly) where key.hasPrefix("oauth.") {
                units.insert(.oauth(key))
            }

            try reconcileSSHKeyChanges(offlineChanges.snapshot())
            for unit in units.sorted(by: { $0.storageKey < $1.storageKey }) {
                switch unit {
                case .sshKey, .legacySSHLibrary:
                    continue
                case .server, .oauth:
                    break
                }
                switch offlineChanges.change(for: unit) {
                case .updated:
                    try replaceCloudUnitFromDevice(unit)
                case .deleted:
                    try deleteCredentialUnit(unit, scopes: [.iCloud])
                case .unchanged, nil:
                    break
                }
            }
            try offlineChanges.markRemoteChangesApplied()
        }

    }

    private func finishLocalCredentialCleanup() throws {
        try store.deleteAll(in: .deviceOnly, where: Self.isSynchronizableCredentialKey)
        try cloudflareTokenStore.deleteAll(
            in: .deviceOnly,
            where: { $0.hasPrefix("oauth.") }
        )
        try offlineChanges.finishOnlineReconciliation()
    }

    private func reconcileSSHKeyChanges(
        _ snapshot: [CredentialSyncUnit: CredentialOfflineChange]
    ) throws {
        let localEntries = try sshKeyEntries(in: .deviceOnly)
        var changes: [UUID: CredentialOfflineChange] = [:]
        for (unit, change) in snapshot {
            if case .sshKey(let id) = unit {
                changes[id] = change
            }
        }
        if snapshot[.legacySSHLibrary] == .updated {
            for entry in localEntries where changes[entry.id] == nil {
                changes[entry.id] = .updated
            }
        }
        guard changes.values.contains(where: { $0 != .unchanged }) else { return }

        let localEntriesByID = Dictionary(uniqueKeysWithValues: localEntries.map { ($0.id, $0) })
        var cloudEntries = try sshKeyEntries(in: .iCloud)
        for (id, change) in changes.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            switch change {
            case .unchanged:
                continue
            case .updated:
                guard let entry = localEntriesByID[id],
                      let privateKey = try store.get(storedKeyDataKey(for: id), scope: .deviceOnly) else {
                    throw KeychainError.itemNotFound
                }
                if let cloudEntry = cloudEntries.first(where: { $0.id == id }),
                   cloudEntry.updatedAt > entry.updatedAt {
                    continue
                }
                try store.set(privateKey, forKey: storedKeyDataKey(for: id), scope: .iCloud)
                guard try store.get(storedKeyDataKey(for: id), scope: .iCloud) == privateKey else {
                    throw KeychainError.copyVerificationFailed
                }

                let passphraseKey = storedKeyPassphraseKey(for: id)
                if let passphrase = try store.get(passphraseKey, scope: .deviceOnly) {
                    try store.set(passphrase, forKey: passphraseKey, scope: .iCloud)
                    guard try store.get(passphraseKey, scope: .iCloud) == passphrase else {
                        throw KeychainError.copyVerificationFailed
                    }
                } else {
                    try store.delete(passphraseKey, scope: .iCloud)
                }

                if let index = cloudEntries.firstIndex(where: { $0.id == id }) {
                    cloudEntries[index] = entry
                } else {
                    cloudEntries.append(entry)
                }
            case .deleted:
                if let deletionDate = offlineChanges.changeDate(for: .sshKey(id)),
                   let cloudEntry = cloudEntries.first(where: { $0.id == id }),
                   cloudEntry.updatedAt > deletionDate {
                    continue
                }
                cloudEntries.removeAll { $0.id == id }
                try store.delete(storedKeyDataKey(for: id), scope: .iCloud)
                try store.delete(storedKeyPassphraseKey(for: id), scope: .iCloud)
            }
        }

        let indexData = try JSONEncoder().encode(cloudEntries)
        try store.set(indexData, forKey: sshKeysIndexKey, scope: .iCloud)
        guard try store.get(sshKeysIndexKey, scope: .iCloud) == indexData else {
            throw KeychainError.copyVerificationFailed
        }
    }

    private func sshKeyEntries(in scope: KeychainStorageScope) throws -> [SSHKeyEntry] {
        guard let data = try store.get(sshKeysIndexKey, scope: scope) else { return [] }
        do {
            return try JSONDecoder().decode([SSHKeyEntry].self, from: data)
        } catch {
            throw KeychainError.decodingFailed
        }
    }

    private func replaceCloudUnitFromDevice(_ unit: CredentialSyncUnit) throws {
        let selectedStore = keychainStore(for: unit)
        let keys = try credentialKeys(
            for: unit,
            store: selectedStore,
            scope: .deviceOnly,
            includingOrphans: false
        )
        let values = try Dictionary(uniqueKeysWithValues: keys.map { key in
            guard let value = try selectedStore.get(key, scope: .deviceOnly) else {
                throw KeychainError.itemNotFound
            }
            return (key, value)
        })

        try deleteCredentialUnit(unit, scopes: [.iCloud])
        for key in keys {
            guard let value = values[key] else { throw KeychainError.itemNotFound }
            try selectedStore.set(value, forKey: key, scope: .iCloud)
        }
        for key in keys {
            guard try selectedStore.get(key, scope: .iCloud) == values[key] else {
                throw KeychainError.copyVerificationFailed
            }
        }
    }
}
