import Foundation
import Testing
@testable import VVTerm

@MainActor
struct TerminalConnectionStatusPresentationTests {
    @Test
    func establishedReconnectUsesBannerInsteadOfBlockingStatus() {
        let presentation = resolve(
            connectionState: .reconnecting(attempt: 2),
            hasEstablishedConnection: true,
            terminalExists: true,
            isReady: true
        )

        #expect(presentation == .hidden)
    }

    @Test
    func automaticReconnectNeverUsesActionSheet() {
        let presentation = resolve(
            connectionState: .reconnecting(attempt: 1),
            terminalExists: false,
            isReady: false
        )

        #expect(presentation == .hidden)
    }

    @Test
    func automaticReconnectHidesTransientDisconnectedActionSheet() {
        let presentation = resolve(
            connectionState: .disconnected,
            hasEstablishedConnection: true,
            automaticReconnectAllowed: true,
            terminalExists: true,
            isReady: true
        )

        #expect(presentation == .hidden)
    }

    @Test
    func automaticReconnectHidesTransientFailedActionSheetBetweenRetryBatches() {
        let presentation = resolve(
            connectionState: .failed(terminalExternalFailure("Connection timed out")),
            hasEstablishedConnection: true,
            automaticReconnectAllowed: true,
            terminalExists: true,
            isReady: true
        )

        #expect(presentation == .hidden)
    }

    @Test
    func onlyTransientSSHFailuresAllowAutomaticRetry() {
        #expect(SSHError.timeout.allowsAutomaticReconnectRetry)
        #expect(SSHError.socketError("reset").allowsAutomaticReconnectRetry)
        #expect(SSHError.moshUDPTimeout.allowsAutomaticReconnectRetry)
        #expect(!SSHError.authenticationFailed.allowsAutomaticReconnectRetry)
        #expect(!SSHError.hostKeyVerificationFailed.allowsAutomaticReconnectRetry)
        #expect(!SSHError.hostKeyApprovalRequired.allowsAutomaticReconnectRetry)
        #expect(!SSHError.moshServerMissing.allowsAutomaticReconnectRetry)
        #expect(!SSHError.startupCommandMayHaveRun.allowsAutomaticReconnectRetry)
    }

    @Test
    func failedEstablishedSessionKeepsRetryScheduledWhileForegroundConditionsChange() {
        #expect(TerminalAutoReconnectPolicy.shouldScheduleRetry(
            automaticReconnectAllowed: true,
            hasEstablishedConnection: true,
            connectionState: .failed(terminalExternalFailure("Temporary transport failure"))
        ))
        #expect(!TerminalAutoReconnectPolicy.shouldScheduleRetry(
            automaticReconnectAllowed: false,
            hasEstablishedConnection: true,
            connectionState: .failed(terminalExternalFailure("Authentication failed"))
        ))
    }

    @Test
    func intentionalTmuxDetachShowsDisconnectedStateInsteadOfReconnectBanner() {
        let presentation = resolve(
            connectionState: .disconnected,
            hasEstablishedConnection: true,
            automaticReconnectAllowed: false,
            terminalExists: true,
            isReady: true,
            disconnectedMessage: "tmux session is still running on the server."
        )

        #expect(
            presentation == .disconnected(
                message: "tmux session is still running on the server."
            )
        )
    }

    @Test
    func reconnectPreparationHidesPreviousFailureSheet() {
        let presentation = resolve(
            connectionState: .failed(terminalExternalFailure("Connection timed out")),
            hasEstablishedConnection: true,
            isReconnectPreparationInFlight: true,
            terminalExists: true,
            isReady: false
        )

        #expect(presentation == .hidden)
    }

    @Test
    func establishedConnectingStateUsesBannerEvenWhileTerminalReattaches() {
        let presentation = resolve(
            connectionState: .connecting,
            hasEstablishedConnection: true,
            terminalExists: false,
            isReady: false
        )

        #expect(presentation == .hidden)
    }

    @Test
    func restoredPaneKeepsReconnectPresentationAcrossViewRecreation() {
        var paneState = TerminalPaneState(
            paneId: UUID(),
            tabId: UUID(),
            serverId: UUID()
        )
        paneState.markConnectionEstablished()
        paneState.connectionState = .disconnected

        let presentation = resolve(
            connectionState: .connecting,
            hasEstablishedConnection: paneState.hasEstablishedConnection,
            terminalExists: false,
            isReady: false
        )

        #expect(presentation == .hidden)
    }

    @Test
    func firstReconnectAttemptUsesReconnectState() {
        #expect(
            TerminalConnectionAttemptPolicy.state(
                attempt: 1,
                hasEstablishedConnection: true
            ) == .reconnecting(attempt: 1)
        )
    }

    @Test
    func firstInitialAttemptUsesConnectingState() {
        #expect(
            TerminalConnectionAttemptPolicy.state(
                attempt: 1,
                hasEstablishedConnection: false
            ) == .connecting
        )
    }

    @Test
    func disconnectedStateCannotStartASecondConnectionDirectly() {
        #expect(!TerminalConnectionStartPolicy.shouldStart(connectionState: .disconnected))
        #expect(TerminalConnectionStartPolicy.shouldStart(connectionState: .reconnecting(attempt: 1)))
    }

    @Test
    func scenePhaseLagCannotReconnectAfterApplicationEnteredBackground() {
        let shouldReconnect = TerminalAutoReconnectPolicy.shouldAttempt(
            sceneIsActive: true,
            applicationIsActive: false,
            appIsLocked: false,
            networkReadiness: .ready,
            automaticReconnectAllowed: true,
            reconnectInFlight: false,
            hasEstablishedConnection: true,
            connectionState: .disconnected
        )

        #expect(!shouldReconnect)
    }

    @Test
    func foregroundReconnectStartsWhenApplicationIsActive() {
        let shouldReconnect = TerminalAutoReconnectPolicy.shouldAttempt(
            sceneIsActive: true,
            applicationIsActive: true,
            appIsLocked: false,
            networkReadiness: .ready,
            automaticReconnectAllowed: true,
            reconnectInFlight: false,
            hasEstablishedConnection: true,
            connectionState: .disconnected
        )

        #expect(shouldReconnect)
    }

    @Test
    func establishedSessionRetriesAfterReconnectBatchFails() {
        let shouldReconnect = TerminalAutoReconnectPolicy.shouldAttempt(
            sceneIsActive: true,
            applicationIsActive: true,
            appIsLocked: false,
            networkReadiness: .ready,
            automaticReconnectAllowed: true,
            reconnectInFlight: false,
            hasEstablishedConnection: true,
            connectionState: .failed(terminalExternalFailure("Network path was not ready"))
        )

        #expect(shouldReconnect)
    }

    @Test
    func initialConnectionFailureDoesNotEnterAutomaticRetryLoop() {
        let shouldReconnect = TerminalAutoReconnectPolicy.shouldAttempt(
            sceneIsActive: true,
            applicationIsActive: true,
            appIsLocked: false,
            networkReadiness: .ready,
            automaticReconnectAllowed: true,
            reconnectInFlight: false,
            hasEstablishedConnection: false,
            connectionState: .failed(terminalExternalFailure("Authentication failed"))
        )

        #expect(!shouldReconnect)
    }

    @Test
    func reconnectAlreadyInFlightRejectsOverlappingActivationTrigger() {
        let shouldReconnect = TerminalAutoReconnectPolicy.shouldAttempt(
            sceneIsActive: true,
            applicationIsActive: true,
            appIsLocked: false,
            networkReadiness: .ready,
            automaticReconnectAllowed: true,
            reconnectInFlight: true,
            hasEstablishedConnection: true,
            connectionState: .disconnected
        )

        #expect(!shouldReconnect)
    }
}
