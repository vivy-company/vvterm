import Foundation
import Testing
@testable import VVTerm

extension TerminalConnectionStatusPresentationTests {
    @Test(arguments: [TerminalNetworkReadiness.unknown, .unavailable])
    func automaticReconnectWaitsForReadyNetwork(readiness: TerminalNetworkReadiness) {
        let shouldReconnect = TerminalAutoReconnectPolicy.shouldAttempt(
            sceneIsActive: true,
            applicationIsActive: true,
            appIsLocked: false,
            networkReadiness: readiness,
            automaticReconnectAllowed: true,
            reconnectInFlight: false,
            hasEstablishedConnection: true,
            connectionState: .disconnected
        )

        #expect(!shouldReconnect)
    }

    @Test
    func allSessionBackendsOfferTheirInstallationGuide() {
        let registry = RemoteSessionBackendRegistry(backends: [
            TmuxRemoteSessionBackend(tmux: RemoteTmuxManager()),
            ZellijRemoteSessionBackend(),
            ZmxRemoteSessionBackend(),
            HerdrRemoteSessionBackend()
        ])
        let expected: [RemoteSessionBackendIdentifier: String] = [
            .tmux: "https://github.com/tmux/tmux/wiki/Installing",
            .zellij: "https://zellij.dev/documentation/installation",
            .zmx: "https://zmx.sh",
            .herdr: "https://herdr.dev/docs/install/"
        ]

        #expect(registry.metadata.count == expected.count)
        for metadata in registry.metadata {
            #expect(metadata.installationGuideURL.absoluteString == expected[metadata.identifier])
            #expect(RemoteSessionSetupPromptPolicy.shouldPresent(
                for: .missing,
                installationGuideURL: metadata.installationGuideURL
            ))
        }
    }

    @Test
    func remoteSessionSetupPromptRequiresMissingOrUnsupportedVersion() {
        #expect(RemoteSessionSetupPromptPolicy.shouldPresent(
            for: .missing,
            installationGuideURL: URL(string: "https://example.com")!
        ))
        #expect(RemoteSessionSetupPromptPolicy.shouldPresent(
            for: .unsupportedVersion("herdr 0.10.0"),
            installationGuideURL: URL(string: "https://herdr.dev/docs/install/")!
        ))
        #expect(!RemoteSessionSetupPromptPolicy.shouldPresent(
            for: .unsupportedVersion("herdr 0.10.0"),
            installationGuideURL: nil
        ))
        #expect(!RemoteSessionSetupPromptPolicy.shouldPresent(for: .missing, installationGuideURL: nil))
        for status in [RemoteSessionStatus.unknown, .background, .foreground, .off, nil] {
            #expect(!RemoteSessionSetupPromptPolicy.shouldPresent(
                for: status,
                installationGuideURL: URL(string: "https://github.com/tmux/tmux/wiki/Installing")!
            ))
        }
    }

    @Test
    func activeWindowSceneWinsWhileSwiftUIPhaseCatchesUp() {
        #expect(
            TerminalSceneActivityPolicy.isActive(
                environmentIsActive: false,
                windowSceneIsActive: true
            )
        )
    }

    @Test
    func backgroundWindowSceneWinsWhileSwiftUIPhaseCatchesUp() {
        #expect(!TerminalSceneActivityPolicy.isActive(
            environmentIsActive: true,
            windowSceneIsActive: false
        ))
    }

    @Test
    func windowSceneActivityFallsBackToSwiftUIBeforeTerminalAttaches() {
        #expect(
            TerminalSceneActivityPolicy.isActive(
                environmentIsActive: true,
                windowSceneIsActive: nil
            )
        )
    }

    @Test
    func initialConnectionUsesProgressPresentation() {
        let presentation = resolve(
            connectionState: .connecting,
            terminalExists: false,
            isReady: false
        )

        #expect(presentation == .connecting(serverName: "Test Server"))
    }

    @Test
    func tmuxSelectionHidesInitialConnectionStatus() {
        let presentation = resolve(
            connectionState: .connecting,
            isAwaitingRemoteSessionSelection: true,
            terminalExists: false,
            isReady: false
        )

        #expect(presentation == .hidden)
    }

    @Test
    func tmuxSelectionSuspendsConnectionWatchdog() {
        let shouldMonitor = TerminalConnectionWatchdogPolicy.shouldMonitor(
            connectionState: .connecting,
            isReady: false,
            terminalExists: false,
            isAwaitingUserSelection: true
        )

        #expect(!shouldMonitor)
    }

    @Test
    func connectionWatchdogResumesAfterTmuxSelection() {
        let shouldMonitor = TerminalConnectionWatchdogPolicy.shouldMonitor(
            connectionState: .connecting,
            isReady: false,
            terminalExists: false,
            isAwaitingUserSelection: false
        )

        #expect(shouldMonitor)
    }

    @Test
    func manualDisconnectedStateCarriesRecoveryContextIntoActionPresentation() {
        let message = "tmux session is still running on the server."
        let presentation = resolve(
            connectionState: .disconnected,
            disconnectedMessage: message
        )

        #expect(presentation == .disconnected(message: message))
    }

    @Test
    func remoteSessionDisconnectMessagesReflectLifecycleReason() {
        #expect(
            TerminalDisconnectReason.externalRemoteSessionTerminated.statusMessage
                == String(localized: "The remote session has ended.")
        )
        #expect(
            TerminalDisconnectReason.remoteSessionDetached.statusMessage
                == String(localized: "The remote session is still running on the server.")
        )
        #expect(TerminalDisconnectReason.transportInterrupted.statusMessage == nil)
    }

    @Test
    func hostKeyFailureEnablesReplacementAction() {
        let presentation = resolve(
            connectionState: .failed(terminalExternalFailure(
                "Host key verification failed",
                retryDisposition: .manual,
                requiredAction: .approveHostKey
            ))
        )

        #expect(
            presentation == .failed(
                message: "Host key verification failed",
                allowsHostKeyReplacement: true
            )
        )
    }

    @Test
    func credentialFailureTakesPrecedenceOverConnectionState() {
        let presentation = resolve(
            credentialLoadErrorMessage: "Failed to load credentials",
            connectionState: .connected,
            terminalExists: true,
            isReady: true
        )

        #expect(
            presentation == .failed(
                message: "Failed to load credentials",
                allowsHostKeyReplacement: false
            )
        )
    }

    @Test
    func dismissedStatusIdentityDoesNotImmediatelyPresentAgain() throws {
        let attemptID = UUID()
        let identity = try #require(TerminalConnectionStatusDismissalPolicy.identity(
            for: .failed(message: "Connection timed out", allowsHostKeyReplacement: false),
            connectionAttemptID: attemptID
        ))

        #expect(!TerminalConnectionStatusDismissalPolicy.shouldPresent(
            identity: identity,
            dismissedIdentity: identity,
            isActive: true
        ))
    }

    @Test
    func dismissingStatusDoesNotChangeItsConnectionPresentation() throws {
        let presentation = TerminalConnectionStatusPresentation.disconnected(
            message: "The remote session ended."
        )
        let identity = try #require(TerminalConnectionStatusDismissalPolicy.identity(
            for: presentation,
            connectionAttemptID: UUID()
        ))

        #expect(identity.presentation == presentation)
    }

    @Test
    func changedStatusPresentsAfterPreviousIdentityWasDismissed() throws {
        let attemptID = UUID()
        let dismissed = try #require(TerminalConnectionStatusDismissalPolicy.identity(
            for: .failed(message: "Timed out", allowsHostKeyReplacement: false),
            connectionAttemptID: attemptID
        ))
        let changed = try #require(TerminalConnectionStatusDismissalPolicy.identity(
            for: .disconnected(message: "The remote session ended."),
            connectionAttemptID: attemptID
        ))

        #expect(TerminalConnectionStatusDismissalPolicy.shouldPresent(
            identity: changed,
            dismissedIdentity: dismissed,
            isActive: true
        ))
    }

    @Test
    func newAttemptPresentsEvenWhenFailureTextIsUnchanged() throws {
        let presentation = TerminalConnectionStatusPresentation.failed(
            message: "Connection timed out",
            allowsHostKeyReplacement: false
        )
        let dismissed = try #require(TerminalConnectionStatusDismissalPolicy.identity(
            for: presentation,
            connectionAttemptID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        ))
        let nextAttempt = try #require(TerminalConnectionStatusDismissalPolicy.identity(
            for: presentation,
            connectionAttemptID: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        ))

        #expect(TerminalConnectionStatusDismissalPolicy.shouldPresent(
            identity: nextAttempt,
            dismissedIdentity: dismissed,
            isActive: true
        ))
    }

    @Test
    func hiddenOrChangedStatusClearsTheRetainedDismissal() throws {
        let dismissed = try #require(TerminalConnectionStatusDismissalPolicy.identity(
            for: .failed(message: "Connection timed out", allowsHostKeyReplacement: false),
            connectionAttemptID: UUID()
        ))

        #expect(TerminalConnectionStatusDismissalPolicy.retainedDismissedIdentity(
            currentIdentity: nil,
            dismissedIdentity: dismissed
        ) == nil)
    }

    @Test
    func onlyRecoveryStatusesCreateSheetIdentities() {
        let attemptID = UUID()

        #expect(TerminalConnectionStatusDismissalPolicy.identity(
            for: .hidden,
            connectionAttemptID: attemptID
        ) == nil)
        #expect(TerminalConnectionStatusDismissalPolicy.identity(
            for: .connecting(serverName: "Production"),
            connectionAttemptID: attemptID
        ) == nil)
        #expect(TerminalConnectionStatusDismissalPolicy.identity(
            for: .disconnected(message: nil),
            connectionAttemptID: attemptID
        ) != nil)
        #expect(TerminalConnectionStatusDismissalPolicy.identity(
            for: .failed(
                message: "Authentication failed",
                allowsHostKeyReplacement: false
            ),
            connectionAttemptID: attemptID
        ) != nil)
    }

    func resolve(
        credentialLoadErrorMessage: String? = nil,
        connectionState: ConnectionState,
        hasEstablishedConnection: Bool = false,
        automaticReconnectAllowed: Bool = false,
        isReconnectPreparationInFlight: Bool = false,
        isAwaitingRemoteSessionSelection: Bool = false,
        terminalExists: Bool = true,
        isReady: Bool = true,
        disconnectedMessage: String? = nil
    ) -> TerminalConnectionStatusPresentation {
        .resolve(
            credentialLoadErrorMessage: credentialLoadErrorMessage,
            connectionState: connectionState,
            serverName: "Test Server",
            hasEstablishedConnection: hasEstablishedConnection,
            automaticReconnectAllowed: automaticReconnectAllowed,
            isReconnectPreparationInFlight: isReconnectPreparationInFlight,
            isAwaitingRemoteSessionSelection: isAwaitingRemoteSessionSelection,
            terminalExists: terminalExists,
            isReady: isReady,
            disconnectedMessage: disconnectedMessage
        )
    }
}
