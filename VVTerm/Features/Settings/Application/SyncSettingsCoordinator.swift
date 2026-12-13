import Combine
import Foundation

@MainActor
final class SyncSettingsCoordinator: ObservableObject {
    enum CredentialFailure: Equatable {
        case toggle
        case sync
        case removal
    }

    @Published private(set) var cloudState: SyncSettingsCloudState
    @Published private(set) var credentialState: SyncSettingsCredentialState
    @Published private(set) var credentialFailure: CredentialFailure?
    @Published private(set) var manualSyncState: SyncSettingsManualSyncState = .idle
    @Published private(set) var lastSuccessfulSyncDate: Date?
    @Published private(set) var lastError: SyncSettingsErrorRecord?
    @Published private(set) var contentSummary: SyncSettingsContentSummary
    @Published private(set) var needsCloudRecovery: Bool

    private let cloud: any SyncSettingsCloudSyncing
    private let credentials: any SyncSettingsCredentialSyncing
    private let data: any SyncSettingsDataRefreshing
    private let content: any SyncSettingsContentSummarizing
    private let history: any SyncSettingsHistoryStoring
    private let runtime: SyncSettingsRuntimeInfo
    private let now: () -> Date
    private var cloudStateObservation: AnyCancellable?
    private var cloudRecoveryObservation: AnyCancellable?
    private var manualSyncOperationID = UUID()

    init(
        cloud: any SyncSettingsCloudSyncing,
        credentials: any SyncSettingsCredentialSyncing,
        data: any SyncSettingsDataRefreshing,
        content: any SyncSettingsContentSummarizing,
        history: any SyncSettingsHistoryStoring,
        runtime: SyncSettingsRuntimeInfo,
        now: @escaping () -> Date = Date.init
    ) {
        self.cloud = cloud
        self.credentials = credentials
        self.data = data
        self.content = content
        self.history = history
        self.runtime = runtime
        self.now = now
        needsCloudRecovery = data.needsCloudRecovery
        cloudState = cloud.currentState
        credentialState = credentials.currentState
        contentSummary = content.currentSummary
        lastSuccessfulSyncDate = [
            history.lastSuccessfulSyncDate,
            cloud.currentState.lastSuccessfulSyncDate,
        ]
        .compactMap { $0 }
        .max()
        cloudRecoveryObservation = data.cloudRecoveryUpdates
            .removeDuplicates()
            .sink { [weak self] in self?.needsCloudRecovery = $0 }
        cloudStateObservation = cloud.stateUpdates
            .removeDuplicates()
            .sink { [weak self] state in
                self?.cloudState = state
                self?.acceptCloudSuccessDate(state.lastSuccessfulSyncDate)
            }
    }

    var userState: SyncSettingsUserState {
        if case .disabled = cloudState.status {
            return .disabled
        }
        if manualSyncState == .running || cloudState.status == .syncing {
            return .syncing
        }
        if needsCloudRecovery || credentialState == .needsAttention {
            return .needsAttention
        }

        switch cloudState.accountState {
        case .noAccount:
            return .signInToICloud
        case .temporarilyUnavailable:
            return .waitingForNetwork
        case .restricted, .couldNotDetermine, .unknown, .failed:
            return .needsAttention
        case .checking:
            return .syncing
        case .disabled:
            return .disabled
        case .available:
            break
        }

        switch manualSyncState {
        case .waitingForNetwork:
            return .waitingForNetwork
        case .accountActionRequired:
            return .signInToICloud
        case .failure:
            return .needsAttention
        case .idle, .running, .success:
            break
        }

        switch cloudState.status {
        case .offline:
            return .waitingForNetwork
        case .error:
            return .needsAttention
        case .disabled:
            return .disabled
        case .idle, .syncing:
            break
        }

        if cloudState.hasBlockedPendingWork {
            return .needsAttention
        }

        if cloudState.pendingOperationCount > 0 {
            return cloudState.hasPendingFailure ? .needsAttention : .waitingForNetwork
        }
        return lastSuccessfulSyncDate == nil ? .readyToSync : .upToDate
    }

    func resolveCloudRecovery(_ choice: AmbiguousCloudRecoveryChoice) async throws {
        try await data.resolveCloudRecovery(choice)
        refreshSnapshots()
        manualSyncState = .idle
    }

    var canSyncNow: Bool {
        cloudState.isAvailable && manualSyncState != .running
    }

    var diagnostics: SyncSettingsDiagnostics {
        SyncSettingsDiagnostics(
            state: userState,
            account: SyncSettingsAccountCategory(cloudState.accountState),
            lastSuccessfulSyncDate: lastSuccessfulSyncDate,
            pendingOperationCount: cloudState.pendingOperationCount,
            quarantinedOperationCount: cloudState.quarantinedOperationCount,
            pendingQueueHealth: cloudState.pendingQueueHealth,
            lastError: lastError,
            runtime: runtime
        )
    }

    @discardableResult
    func setSyncEnabled(_ enabled: Bool) -> Bool {
        invalidateManualSync()
        do {
            try credentials.prepareCredentialStorage(isSyncEnabled: enabled)
        } catch {
            credentialFailure = .toggle
            credentialState = .needsAttention
            recordError(.credentials)
            return false
        }

        credentialFailure = nil
        credentialState = enabled ? .storedInICloudKeychain : .storedOnThisDevice
        if !enabled {
            data.handleSyncDisabled()
        }
        cloud.setSyncEnabled(enabled)
        refreshSnapshots()
        return true
    }

    func syncNow() async {
        guard manualSyncState != .running else { return }
        manualSyncOperationID = UUID()
        let operationID = manualSyncOperationID
        manualSyncState = .running
        credentialFailure = nil

        await cloud.checkAccountStatus()
        guard isCurrentManualSync(operationID) else { return }
        refreshSnapshots()

        guard cloudState.isAvailable else {
            finishUnavailableSync()
            return
        }

        var credentialSyncFailed = false
        do {
            try credentials.prepareCredentialStorage(isSyncEnabled: true)
            credentialState = credentials.currentState
        } catch {
            credentialSyncFailed = true
            credentialFailure = .sync
            credentialState = .needsAttention
            recordError(.credentials)
        }

        do {
            try await data.syncNow()
        } catch is CancellationError {
            guard isCurrentManualSync(operationID) else { return }
            manualSyncState = .idle
            refreshSnapshots()
            return
        } catch {
            guard isCurrentManualSync(operationID) else { return }
            manualSyncState = .failure
            recordError(.cloudData)
            refreshSnapshots()
            return
        }

        guard isCurrentManualSync(operationID) else { return }
        refreshSnapshots()
        if credentialSyncFailed {
            manualSyncState = .failure
            return
        }
        if cloudState.status == .offline {
            manualSyncState = .waitingForNetwork
            recordError(.network)
            return
        }
        if cloudState.status == .error || cloudState.hasPendingFailure || cloudState.hasBlockedPendingWork {
            manualSyncState = .failure
            recordError(.cloudData)
            return
        }
        if cloudState.pendingOperationCount > 0 {
            manualSyncState = .waitingForNetwork
            recordError(.network)
            return
        }

        let successDate = now()
        guard isCurrentManualSync(operationID) else { return }
        do {
            try history.recordSuccessfulSync(at: successDate)
            lastSuccessfulSyncDate = successDate
            lastError = nil
            manualSyncState = .success
        } catch {
            manualSyncState = .failure
            recordError(.cloudData)
        }
    }

    func checkICloudStatus() async {
        guard manualSyncState != .running else { return }
        await cloud.checkAccountStatus()
        refreshSnapshots()
    }

    @discardableResult
    func removeCredentialsFromICloud() -> Bool {
        do {
            try credentials.removeCredentialsFromICloud()
            credentialFailure = nil
            credentialState = credentials.currentState
            return true
        } catch {
            credentialFailure = .removal
            credentialState = .needsAttention
            recordError(.credentials)
            return false
        }
    }

    func refreshSnapshots() {
        cloudState = cloud.currentState
        contentSummary = content.currentSummary
        acceptCloudSuccessDate(cloudState.lastSuccessfulSyncDate)
        if credentialFailure == nil {
            credentialState = credentials.currentState
        }
    }

    private func finishUnavailableSync() {
        switch cloudState.accountState {
        case .noAccount:
            manualSyncState = .accountActionRequired
            recordError(.account)
        case .temporarilyUnavailable:
            manualSyncState = .waitingForNetwork
            recordError(.network)
        case .checking, .available, .restricted, .couldNotDetermine, .unknown, .failed, .disabled:
            manualSyncState = .failure
            recordError(.account)
        }
    }

    private func invalidateManualSync() {
        manualSyncOperationID = UUID()
        manualSyncState = .idle
    }

    private func isCurrentManualSync(_ operationID: UUID) -> Bool {
        manualSyncOperationID == operationID
    }

    private func recordError(_ category: SyncSettingsErrorCategory) {
        lastError = SyncSettingsErrorRecord(category: category, date: now())
    }

    private func acceptCloudSuccessDate(_ date: Date?) {
        guard let date, date > (lastSuccessfulSyncDate ?? .distantPast) else { return }
        lastSuccessfulSyncDate = date
        do {
            try history.recordSuccessfulSync(at: date)
        } catch {
            recordError(.cloudData)
        }
    }
}
