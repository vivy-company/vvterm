import Foundation

nonisolated struct CredentialOfflineWriteOperation: Sendable {
    let targetKey: String
    let value: Data?
}

nonisolated struct CredentialOfflineWritePlan: Codable, Equatable, Sendable {
    struct Operation: Codable, Equatable, Sendable {
        let targetKey: String
        let stagingKey: String?
    }

    let unitStorageKey: String
    let operations: [Operation]
}

/// Stages secrets in device-only Keychain storage before making their change intent durable.
/// UserDefaults contains only target and staging key names, never credential values.
nonisolated final class CredentialOfflineWriteTransaction: @unchecked Sendable {
    private static let stagingPrefix = "vvterm.offline-write-stage."

    private let store: KeychainStore
    private let offlineChanges: CredentialOfflineChangeStore

    init(
        store: KeychainStore,
        offlineChanges: CredentialOfflineChangeStore
    ) {
        self.store = store
        self.offlineChanges = offlineChanges
    }

    var hasPendingWrite: Bool {
        offlineChanges.hasOfflineWritePlan(service: store.service)
    }

    func commitUpdate(
        for unit: CredentialSyncUnit,
        operations: [CredentialOfflineWriteOperation]
    ) throws {
        try resumePendingWrite()
        guard offlineChanges.reconciliationPhase != .preparingOfflineSnapshot,
              offlineChanges.reconciliationPhase != .localCleanup else {
            throw CredentialSyncError.offlineReconciliationPending
        }

        let transactionID = UUID().uuidString
        var stagedKeys: [String] = []
        let planOperations: [CredentialOfflineWritePlan.Operation]
        do {
            planOperations = try operations.enumerated().map { index, operation in
                guard let value = operation.value else {
                    return .init(targetKey: operation.targetKey, stagingKey: nil)
                }
                let stagingKey = "\(Self.stagingPrefix)\(transactionID).\(index)"
                try store.set(value, forKey: stagingKey, scope: .deviceOnly)
                guard try store.get(stagingKey, scope: .deviceOnly) == value else {
                    throw KeychainError.copyVerificationFailed
                }
                stagedKeys.append(stagingKey)
                return .init(targetKey: operation.targetKey, stagingKey: stagingKey)
            }
            try offlineChanges.saveOfflineWritePlan(
                CredentialOfflineWritePlan(
                    unitStorageKey: unit.storageKey,
                    operations: planOperations
                ),
                service: store.service
            )
        } catch {
            if !hasPendingWrite {
                for key in stagedKeys {
                    try? store.delete(key, scope: .deviceOnly)
                }
            }
            throw error
        }

        try resumePendingWrite()
    }

    func resumePendingWrite() throws {
        guard let plan = try offlineChanges.loadOfflineWritePlan(service: store.service) else {
            try removeOrphanedStagingValues()
            return
        }
        guard let unit = CredentialSyncUnit(storageKey: plan.unitStorageKey) else {
            throw CredentialOfflineChangeStoreError.persistenceFailed
        }

        try offlineChanges.record(.updated, for: unit)
        for operation in plan.operations {
            if let stagingKey = operation.stagingKey {
                guard let value = try store.get(stagingKey, scope: .deviceOnly) else {
                    throw KeychainError.itemNotFound
                }
                try store.set(value, forKey: operation.targetKey, scope: .deviceOnly)
                guard try store.get(operation.targetKey, scope: .deviceOnly) == value else {
                    throw KeychainError.copyVerificationFailed
                }
            } else {
                try store.delete(operation.targetKey, scope: .deviceOnly)
                guard try !store.contains(operation.targetKey, scope: .deviceOnly) else {
                    throw KeychainError.copyVerificationFailed
                }
            }
        }
        try offlineChanges.clearOfflineWritePlan(service: store.service)
        for operation in plan.operations {
            if let stagingKey = operation.stagingKey {
                try? store.delete(stagingKey, scope: .deviceOnly)
            }
        }
    }

    private func removeOrphanedStagingValues() throws {
        for key in try store.keys(in: .deviceOnly) where key.hasPrefix(Self.stagingPrefix) {
            try store.delete(key, scope: .deviceOnly)
        }
    }
}

nonisolated enum CredentialOfflineChangeStoreError: Error, Equatable, Sendable {
    case persistenceFailed
}

nonisolated enum CredentialSyncError: LocalizedError, Equatable, Sendable {
    case offlineReconciliationPending
    case syncMustBeDisabled

    var errorDescription: String? {
        switch self {
        case .offlineReconciliationPending:
            "Credential reconciliation must finish before credentials can change."
        case .syncMustBeDisabled:
            "Turn off iCloud Sync before removing credentials from iCloud Keychain."
        }
    }
}
