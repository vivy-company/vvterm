import Combine
import Foundation
import Testing
@testable import VVTerm

extension SyncSettingsCoordinatorTests {
    @Test
    func syncToggleInvalidatesAnOlderManualSync() async {
        let data = SyncSettingsDataSpy()
        data.suspendsSync = true
        let history = SyncSettingsHistorySpy()
        let coordinator = makeCoordinator(data: data, history: history)

        let staleSync = Task { await coordinator.syncNow() }
        while data.syncCount == 0 {
            await Task.yield()
        }

        #expect(coordinator.setSyncEnabled(false))
        #expect(coordinator.setSyncEnabled(true))
        await coordinator.syncNow()

        #expect(data.syncCount == 2)
        #expect(history.recordedDates.count == 1)
        #expect(coordinator.manualSyncState == .success)

        data.resumeSync()
        await staleSync.value

        #expect(history.recordedDates.count == 1)
        #expect(coordinator.manualSyncState == .success)
        #expect(coordinator.userState == .upToDate)
    }

    @Test
    func offlineSyncKeepsPendingChangesAndReportsWaiting() async {
        let cloud = SyncSettingsCloudSpy(
            state: SyncSettingsCloudState(
                status: .offline,
                isAvailable: false,
                accountState: .temporarilyUnavailable,
                pendingOperationCount: 3,
                hasPendingFailure: false,
                lastSuccessfulSyncDate: nil
            )
        )
        let data = SyncSettingsDataSpy()
        let coordinator = makeCoordinator(cloud: cloud, data: data)

        await coordinator.syncNow()

        #expect(data.syncCount == 0)
        #expect(coordinator.cloudState.pendingOperationCount == 3)
        #expect(coordinator.manualSyncState == .waitingForNetwork)
        #expect(coordinator.userState == .waitingForNetwork)
    }

    @Test
    func missingAccountReportsSignInAction() async {
        let cloud = SyncSettingsCloudSpy(
            state: SyncSettingsCloudState(
                status: .offline,
                isAvailable: false,
                accountState: .noAccount,
                pendingOperationCount: 0,
                hasPendingFailure: false,
                lastSuccessfulSyncDate: nil
            )
        )
        let coordinator = makeCoordinator(cloud: cloud)

        await coordinator.syncNow()

        #expect(coordinator.manualSyncState == .accountActionRequired)
        #expect(coordinator.userState == .signInToICloud)
    }

    @Test
    func cloudSuccessDoesNotHideCredentialFailure() async {
        let credentials = SyncSettingsCredentialSpy()
        credentials.prepareError = TestError.failed
        let data = SyncSettingsDataSpy()
        let history = SyncSettingsHistorySpy()
        let coordinator = makeCoordinator(
            credentials: credentials,
            data: data,
            history: history
        )

        await coordinator.syncNow()

        #expect(data.syncCount == 1)
        #expect(coordinator.credentialState == .needsAttention)
        #expect(coordinator.credentialFailure == .sync)
        #expect(coordinator.manualSyncState == .failure)
        #expect(history.recordedDates.isEmpty)
    }

    @Test
    func quarantinedMutationPreventsUpToDateAndManualSuccess() async {
        let cloud = SyncSettingsCloudSpy(
            state: SyncSettingsCloudState(
                status: .idle,
                isAvailable: true,
                accountState: .available,
                pendingOperationCount: 0,
                hasPendingFailure: false,
                quarantinedOperationCount: 1,
                lastSuccessfulSyncDate: nil
            )
        )
        let history = SyncSettingsHistorySpy()
        let coordinator = makeCoordinator(cloud: cloud, history: history)

        await coordinator.syncNow()

        #expect(coordinator.manualSyncState == .failure)
        #expect(coordinator.userState == .needsAttention)
        #expect(history.recordedDates.isEmpty)
        #expect(coordinator.diagnostics.pendingOperationCount == 0)
        #expect(coordinator.diagnostics.quarantinedOperationCount == 1)
    }

    @Test
    func blockedQueueMigrationPreventsUpToDateAndManualSuccess() async {
        let cloud = SyncSettingsCloudSpy(
            state: SyncSettingsCloudState(
                status: .idle,
                isAvailable: true,
                accountState: .available,
                pendingOperationCount: 0,
                hasPendingFailure: false,
                pendingQueueHealth: .migrationBlocked,
                lastSuccessfulSyncDate: nil
            )
        )
        let history = SyncSettingsHistorySpy()
        let coordinator = makeCoordinator(cloud: cloud, history: history)

        await coordinator.syncNow()

        #expect(coordinator.manualSyncState == .failure)
        #expect(coordinator.userState == .needsAttention)
        #expect(history.recordedDates.isEmpty)
        #expect(coordinator.diagnostics.pendingQueueHealth == .migrationBlocked)
    }

    @Test
    func availableCloudWithoutSuccessfulSyncReportsReadyToSync() {
        let coordinator = makeCoordinator()

        #expect(coordinator.userState == .readyToSync)
        #expect(
            SyncSettingsContentSyncState(
                syncEnabled: true,
                userState: coordinator.userState,
                lastSuccessfulSyncDate: coordinator.lastSuccessfulSyncDate
            ) == .included
        )
    }

    @Test
    func credentialRemovalIsASeparateConfirmedAction() {
        let credentials = SyncSettingsCredentialSpy()
        let coordinator = makeCoordinator(credentials: credentials)

        #expect(coordinator.removeCredentialsFromICloud())
        #expect(credentials.removalCount == 1)
        #expect(coordinator.credentialState == .storedOnThisDevice)
    }

    @Test
    func diagnosticsContainOnlyAllowlistedOperationalFields() async {
        let credentials = SyncSettingsCredentialSpy()
        credentials.prepareError = TestError.failed
        let coordinator = makeCoordinator(
            credentials: credentials,
            runtime: SyncSettingsRuntimeInfo(
                appVersion: "2.15",
                buildVersion: "419",
                platform: "iOS 27.0"
            ),
            now: { Date(timeIntervalSince1970: 0) }
        )

        await coordinator.syncNow()
        let diagnostics = coordinator.diagnostics.text

        #expect(diagnostics.contains("Status: needsAttention"))
        #expect(diagnostics.contains("iCloud Account: available"))
        #expect(diagnostics.contains("Pending Changes: 0"))
        #expect(diagnostics.contains("Last Error Category: credentials"))
        #expect(diagnostics.contains("App Version: 2.15 (419)"))
        #expect(diagnostics.contains("Platform: iOS 27.0"))
        #expect(!diagnostics.localizedCaseInsensitiveContains("password"))
        #expect(!diagnostics.localizedCaseInsensitiveContains("private key"))
        #expect(!diagnostics.localizedCaseInsensitiveContains("example.com"))
        #expect(!diagnostics.localizedCaseInsensitiveContains("oauth token"))
    }

    @Test
    func recoveryStateFollowsServerDataAndSuccessfulResolution() async throws {
        let data = SyncSettingsDataSpy()
        let coordinator = makeCoordinator(data: data)
        #expect(!coordinator.needsCloudRecovery)
        data.recovery.send(true)
        #expect(coordinator.needsCloudRecovery)
        #expect(coordinator.userState == .needsAttention)
        try await coordinator.resolveCloudRecovery(.keepLocal)
        #expect(data.recoveryChoices == [.keepLocal])
        #expect(!coordinator.needsCloudRecovery)
    }

    @Test
    func failedRecoveryKeepsReviewAvailable() async {
        let data = SyncSettingsDataSpy()
        data.recovery.send(true)
        data.syncError = NSError(domain: "test", code: 1)
        let coordinator = makeCoordinator(data: data)
        do {
            try await coordinator.resolveCloudRecovery(.uploadLocal)
            Issue.record("Expected recovery failure")
        } catch {}
        #expect(coordinator.needsCloudRecovery)
    }

    func makeCoordinator(
        cloud: SyncSettingsCloudSpy? = nil,
        credentials: SyncSettingsCredentialSpy? = nil,
        data: SyncSettingsDataSpy? = nil,
        content: SyncSettingsContentSpy? = nil,
        history: SyncSettingsHistorySpy? = nil,
        runtime: SyncSettingsRuntimeInfo = .testValue,
        now: @escaping () -> Date = Date.init
    ) -> SyncSettingsCoordinator {
        SyncSettingsCoordinator(
            cloud: cloud ?? SyncSettingsCloudSpy(),
            credentials: credentials ?? SyncSettingsCredentialSpy(),
            data: data ?? SyncSettingsDataSpy(),
            content: content ?? SyncSettingsContentSpy(),
            history: history ?? SyncSettingsHistorySpy(),
            runtime: runtime,
            now: now
        )
    }
}

extension SyncSettingsCloudState {
    static let available = SyncSettingsCloudState(
        status: .idle,
        isAvailable: true,
        accountState: .available,
        pendingOperationCount: 0,
        hasPendingFailure: false,
        lastSuccessfulSyncDate: nil
    )
}

private extension SyncSettingsRuntimeInfo {
    static let testValue = SyncSettingsRuntimeInfo(
        appVersion: "test",
        buildVersion: "test",
        platform: "test"
    )
}
