import Combine
import Foundation
import Testing
@testable import VVTerm

@MainActor
final class SyncSettingsActionLog {
    var events: [String] = []
}

@MainActor
final class SyncSettingsCloudSpy: SyncSettingsCloudSyncing {
    let states: CurrentValueSubject<SyncSettingsCloudState, Never>
    let actionLog: SyncSettingsActionLog
    var toggles: [Bool] = []
    var accountCheckCount = 0

    init(
        state: SyncSettingsCloudState = .available,
        actionLog: SyncSettingsActionLog? = nil
    ) {
        states = CurrentValueSubject(state)
        self.actionLog = actionLog ?? SyncSettingsActionLog()
    }

    var currentState: SyncSettingsCloudState { states.value }
    var stateUpdates: AnyPublisher<SyncSettingsCloudState, Never> {
        states.eraseToAnyPublisher()
    }

    func setSyncEnabled(_ enabled: Bool) {
        toggles.append(enabled)
        actionLog.events.append("cloud:\(enabled)")
    }

    func checkAccountStatus() async {
        accountCheckCount += 1
    }
}

@MainActor
final class SyncSettingsCredentialSpy: SyncSettingsCredentialSyncing {
    let actionLog: SyncSettingsActionLog
    var currentState: SyncSettingsCredentialState = .storedInICloudKeychain
    var preparedValues: [Bool] = []
    var prepareError: Error?
    var removalCount = 0
    var removalError: Error?

    init(actionLog: SyncSettingsActionLog? = nil) {
        self.actionLog = actionLog ?? SyncSettingsActionLog()
    }

    func prepareCredentialStorage(isSyncEnabled: Bool) throws {
        preparedValues.append(isSyncEnabled)
        actionLog.events.append("credentials:\(isSyncEnabled)")
        if let prepareError { throw prepareError }
        currentState = isSyncEnabled ? .storedInICloudKeychain : .storedOnThisDevice
    }

    func removeCredentialsFromICloud() throws {
        removalCount += 1
        if let removalError { throw removalError }
        currentState = .storedOnThisDevice
    }
}

@MainActor
final class SyncSettingsDataSpy: SyncSettingsDataRefreshing {
    let actionLog: SyncSettingsActionLog
    let recovery = CurrentValueSubject<Bool, Never>(false)
    var needsCloudRecovery: Bool { recovery.value }
    var cloudRecoveryUpdates: AnyPublisher<Bool, Never> { recovery.eraseToAnyPublisher() }
    var recoveryChoices: [AmbiguousCloudRecoveryChoice] = []
    func resolveCloudRecovery(_ choice: AmbiguousCloudRecoveryChoice) async throws {
        recoveryChoices.append(choice)
        if let syncError { throw syncError }
        recovery.send(false)
    }
    var disabledCount = 0
    var syncCount = 0
    var syncError: Error?
    var suspendsSync = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(actionLog: SyncSettingsActionLog? = nil) {
        self.actionLog = actionLog ?? SyncSettingsActionLog()
    }

    func handleSyncDisabled() {
        disabledCount += 1
        actionLog.events.append("data-disabled")
    }

    func syncNow() async throws {
        syncCount += 1
        actionLog.events.append("data-synced")
        if suspendsSync {
            suspendsSync = false
            await withCheckedContinuation { continuation = $0 }
        }
        if let syncError { throw syncError }
    }

    func resumeSync() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
final class SyncSettingsContentSpy: SyncSettingsContentSummarizing {
    var currentSummary = SyncSettingsContentSummary(
        workspaceCount: 2,
        serverCount: 7,
        customThemeCount: 3,
        customFontCount: 2,
        serverCredentialCount: 6,
        reusableSSHKeyCount: 4
    )
}

@MainActor
final class SyncSettingsHistorySpy: SyncSettingsHistoryStoring {
    var lastSuccessfulSyncDate: Date?
    var recordedDates: [Date] = []
    var error: Error?

    func recordSuccessfulSync(at date: Date) throws {
        if let error { throw error }
        recordedDates.append(date)
        lastSuccessfulSyncDate = date
    }
}

@MainActor
struct SyncSettingsCoordinatorTests {
    enum TestError: Error {
        case failed
    }

    @Test
    func publishesCloudStateAndChecksAccountWithoutStartingDataSync() async {
        let cloud = SyncSettingsCloudSpy()
        let data = SyncSettingsDataSpy()
        let coordinator = makeCoordinator(cloud: cloud, data: data)
        let updatedState = SyncSettingsCloudState(
            status: .offline,
            isAvailable: false,
            accountState: .temporarilyUnavailable,
            pendingOperationCount: 2,
            hasPendingFailure: false,
            lastSuccessfulSyncDate: nil
        )

        cloud.states.send(updatedState)
        await coordinator.checkICloudStatus()

        #expect(coordinator.cloudState == updatedState)
        #expect(cloud.accountCheckCount == 1)
        #expect(data.syncCount == 0)
    }

    @Test
    func refreshSnapshotsPublishesDerivedContentCounts() {
        let content = SyncSettingsContentSpy()
        let coordinator = makeCoordinator(content: content)
        let updated = SyncSettingsContentSummary(
            workspaceCount: 3,
            serverCount: 8,
            customThemeCount: 4,
            customFontCount: 3,
            serverCredentialCount: 7,
            reusableSSHKeyCount: 5
        )

        content.currentSummary = updated
        coordinator.refreshSnapshots()

        #expect(coordinator.contentSummary == updated)
    }

    @Test
    func recordsSuccessfulBackgroundCloudSyncDate() async {
        let cloud = SyncSettingsCloudSpy()
        let history = SyncSettingsHistorySpy()
        let coordinator = makeCoordinator(cloud: cloud, history: history)
        let successDate = Date(timeIntervalSince1970: 123)

        cloud.states.send(
            SyncSettingsCloudState(
                status: .idle,
                isAvailable: true,
                accountState: .available,
                pendingOperationCount: 0,
                hasPendingFailure: false,
                lastSuccessfulSyncDate: successDate
            )
        )
        await Task.yield()

        #expect(coordinator.lastSuccessfulSyncDate == successDate)
        #expect(history.recordedDates == [successDate])
    }

    @Test
    func enablingSyncPreparesCredentialsBeforeCloudToggle() {
        let actionLog = SyncSettingsActionLog()
        let cloud = SyncSettingsCloudSpy(actionLog: actionLog)
        let credentials = SyncSettingsCredentialSpy(actionLog: actionLog)
        let data = SyncSettingsDataSpy(actionLog: actionLog)
        let coordinator = makeCoordinator(
            cloud: cloud,
            credentials: credentials,
            data: data
        )

        #expect(coordinator.setSyncEnabled(true))
        #expect(credentials.preparedValues == [true])
        #expect(cloud.toggles == [true])
        #expect(data.disabledCount == 0)
        #expect(data.syncCount == 0)
        #expect(actionLog.events == ["credentials:true", "cloud:true"])
    }

    @Test
    func disablingSyncKeepsLocalDataAndStopsSyncBeforeCloudToggle() {
        let actionLog = SyncSettingsActionLog()
        let cloud = SyncSettingsCloudSpy(actionLog: actionLog)
        let credentials = SyncSettingsCredentialSpy(actionLog: actionLog)
        let data = SyncSettingsDataSpy(actionLog: actionLog)
        credentials.prepareError = TestError.failed
        let coordinator = makeCoordinator(
            cloud: cloud,
            credentials: credentials,
            data: data
        )

        #expect(!coordinator.setSyncEnabled(true))
        #expect(coordinator.credentialFailure == .toggle)
        #expect(cloud.toggles.isEmpty)
        #expect(data.disabledCount == 0)

        credentials.prepareError = nil
        actionLog.events.removeAll()
        #expect(coordinator.setSyncEnabled(false))
        #expect(coordinator.credentialFailure == nil)
        #expect(credentials.preparedValues == [true, false])
        #expect(data.disabledCount == 1)
        #expect(cloud.toggles == [false])
        #expect(actionLog.events == ["credentials:false", "data-disabled", "cloud:false"])
        #expect(coordinator.credentialState == .storedOnThisDevice)
    }

    @Test
    func syncNowRunsCompleteOwnerOnceAndRecordsRealSuccess() async {
        let successDate = Date(timeIntervalSince1970: 1_234)
        let cloud = SyncSettingsCloudSpy()
        let credentials = SyncSettingsCredentialSpy()
        let data = SyncSettingsDataSpy()
        let history = SyncSettingsHistorySpy()
        let coordinator = makeCoordinator(
            cloud: cloud,
            credentials: credentials,
            data: data,
            history: history,
            now: { successDate }
        )

        await coordinator.syncNow()

        #expect(cloud.accountCheckCount == 1)
        #expect(credentials.preparedValues == [true])
        #expect(data.syncCount == 1)
        #expect(history.recordedDates == [successDate])
        #expect(coordinator.lastSuccessfulSyncDate == successDate)
        #expect(coordinator.manualSyncState == .success)
        #expect(coordinator.userState == .upToDate)
    }

    @Test
    func repeatedSyncNowCallsDoNotOverlap() async {
        let data = SyncSettingsDataSpy()
        data.suspendsSync = true
        let coordinator = makeCoordinator(data: data)

        let first = Task { await coordinator.syncNow() }
        await Task.yield()
        let second = Task { await coordinator.syncNow() }
        await Task.yield()

        #expect(data.syncCount == 1)
        #expect(coordinator.manualSyncState == .running)

        data.resumeSync()
        await first.value
        await second.value
        #expect(data.syncCount == 1)
    }
}
