import Combine
import Foundation

nonisolated struct SyncSettingsCloudState: Equatable, Sendable {
    nonisolated enum Status: Equatable, Sendable {
        case idle
        case syncing
        case error
        case offline
        case disabled
    }

    let status: Status
    let isAvailable: Bool
    let accountState: CloudKitAccountState
    let pendingOperationCount: Int
    let hasPendingFailure: Bool
    let quarantinedOperationCount: Int
    let pendingQueueHealth: PendingCloudKitQueueHealth
    let lastSuccessfulSyncDate: Date?

    init(
        status: Status,
        isAvailable: Bool,
        accountState: CloudKitAccountState,
        pendingOperationCount: Int,
        hasPendingFailure: Bool,
        quarantinedOperationCount: Int = 0,
        pendingQueueHealth: PendingCloudKitQueueHealth = .ready,
        lastSuccessfulSyncDate: Date?
    ) {
        self.status = status
        self.isAvailable = isAvailable
        self.accountState = accountState
        self.pendingOperationCount = pendingOperationCount
        self.hasPendingFailure = hasPendingFailure
        self.quarantinedOperationCount = quarantinedOperationCount
        self.pendingQueueHealth = pendingQueueHealth
        self.lastSuccessfulSyncDate = lastSuccessfulSyncDate
    }

    var outstandingOperationCount: Int {
        pendingOperationCount + quarantinedOperationCount
    }

    var hasBlockedPendingWork: Bool {
        quarantinedOperationCount > 0 || pendingQueueHealth == .migrationBlocked
    }
}

nonisolated enum SyncSettingsCredentialState: Equatable, Sendable {
    case storedInICloudKeychain
    case storedOnThisDevice
    case needsAttention
}

nonisolated enum SyncSettingsUserState: Equatable, Sendable {
    case readyToSync
    case upToDate
    case syncing
    case waitingForNetwork
    case signInToICloud
    case needsAttention
    case disabled
}

nonisolated enum SyncSettingsManualSyncState: Equatable, Sendable {
    case idle
    case running
    case success
    case waitingForNetwork
    case accountActionRequired
    case failure
}

nonisolated enum SyncSettingsErrorCategory: String, Equatable, Sendable {
    case account
    case cloudData
    case credentials
    case network
}

nonisolated struct SyncSettingsErrorRecord: Equatable, Sendable {
    let category: SyncSettingsErrorCategory
    let date: Date
}

nonisolated struct SyncSettingsRuntimeInfo: Equatable, Sendable {
    let appVersion: String
    let buildVersion: String
    let platform: String
}

nonisolated struct SyncSettingsContentSummary: Equatable, Sendable {
    let workspaceCount: Int
    let serverCount: Int
    let customThemeCount: Int
    let customFontCount: Int
    let serverCredentialCount: Int
    let reusableSSHKeyCount: Int
}

nonisolated enum SyncSettingsAccountCategory: String, Equatable, Sendable {
    case available
    case checking
    case noAccount
    case restricted
    case temporarilyUnavailable
    case unavailable

    init(_ state: CloudKitAccountState) {
        switch state {
        case .available:
            self = .available
        case .checking:
            self = .checking
        case .noAccount:
            self = .noAccount
        case .restricted:
            self = .restricted
        case .temporarilyUnavailable:
            self = .temporarilyUnavailable
        case .couldNotDetermine, .unknown, .failed:
            self = .unavailable
        case .disabled:
            self = .unavailable
        }
    }
}

nonisolated struct SyncSettingsDiagnostics: Equatable, Sendable {
    let state: SyncSettingsUserState
    let account: SyncSettingsAccountCategory
    let lastSuccessfulSyncDate: Date?
    let pendingOperationCount: Int
    let quarantinedOperationCount: Int
    let pendingQueueHealth: PendingCloudKitQueueHealth
    let lastError: SyncSettingsErrorRecord?
    let runtime: SyncSettingsRuntimeInfo

    var text: String {
        var lines = [
            "VVTerm Sync Diagnostics",
            "Status: \(state.diagnosticValue)",
            "iCloud Account: \(account.rawValue)",
            "Last Successful Sync: \(lastSuccessfulSyncDate.map(Self.format) ?? "none")",
            "Pending Changes: \(pendingOperationCount)",
            "Quarantined Changes: \(quarantinedOperationCount)",
            "Pending Queue: \(pendingQueueHealth.diagnosticValue)",
            "App Version: \(runtime.appVersion) (\(runtime.buildVersion))",
            "Platform: \(runtime.platform)",
        ]
        if let lastError {
            lines.append("Last Error Category: \(lastError.category.rawValue)")
            lines.append("Last Error Time: \(Self.format(lastError.date))")
        }
        return lines.joined(separator: "\n")
    }

    private static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

private extension PendingCloudKitQueueHealth {
    nonisolated var diagnosticValue: String {
        switch self {
        case .ready: "ready"
        case .migrationBlocked: "migrationBlocked"
        }
    }
}

private extension SyncSettingsUserState {
    nonisolated var diagnosticValue: String {
        switch self {
        case .readyToSync: "readyToSync"
        case .upToDate: "upToDate"
        case .syncing: "syncing"
        case .waitingForNetwork: "waitingForNetwork"
        case .signInToICloud: "signInToICloud"
        case .needsAttention: "needsAttention"
        case .disabled: "disabled"
        }
    }
}

@MainActor
protocol SyncSettingsCloudSyncing: AnyObject {
    var currentState: SyncSettingsCloudState { get }
    var stateUpdates: AnyPublisher<SyncSettingsCloudState, Never> { get }

    func setSyncEnabled(_ enabled: Bool)
    func checkAccountStatus() async
}

@MainActor
protocol SyncSettingsCredentialSyncing: AnyObject {
    var currentState: SyncSettingsCredentialState { get }

    func prepareCredentialStorage(isSyncEnabled: Bool) throws
    func removeCredentialsFromICloud() throws
}

@MainActor
protocol SyncSettingsDataRefreshing: AnyObject {
    var needsCloudRecovery: Bool { get }
    var cloudRecoveryUpdates: AnyPublisher<Bool, Never> { get }
    func resolveCloudRecovery(_ choice: AmbiguousCloudRecoveryChoice) async throws
    func handleSyncDisabled()
    func syncNow() async throws
}

@MainActor
protocol SyncSettingsContentSummarizing: AnyObject {
    var currentSummary: SyncSettingsContentSummary { get }
}

@MainActor
protocol SyncSettingsHistoryStoring: AnyObject {
    var lastSuccessfulSyncDate: Date? { get }
    func recordSuccessfulSync(at date: Date) throws
}
