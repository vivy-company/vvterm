import Foundation
import SwiftUI
import os.log
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension TerminalPaneView {
    var voiceTriggerHandlerForTerminal: ((TerminalVoicePresentationState.RecordingStyle) -> Void)? {
        #if os(iOS)
        guard isTabSelected, isFocused else { return nil }
        return { style in
            guard connectionState.isConnected, isReady else { return }
            onVoiceTrigger(style)
        }
        #else
        guard showsVoiceButton, connectionState.isConnected, isReady else { return nil }
        return onVoiceTrigger
        #endif
    }

    func continueWithoutRemoteSession() {
        remoteSessionCoordinator.disable(for: server.id)
    }

    func handleRemoteSessionInstallation() {
        guard let url = remoteSessionBackendMetadata?.installationGuideURL else { return }
        openURL(url)
    }

    func presentHostKeyTrustConfirmation() {
        securityApprovalRequest = securityActions.pendingHostKeyApproval(server)
    }

    func rejectHostKeyChallenge(_ request: ServerSecurityApprovalRequest) {
        securityActions.reject(request)
        if securityApprovalRequest == request {
            securityApprovalRequest = nil
        }
    }

    func approveHostKeyChallengeAndRetry(_ request: ServerSecurityApprovalRequest) {
        switch securityActions.approve(request, server) {
        case .approved:
            if securityApprovalRequest == request {
                securityApprovalRequest = nil
            }
            retryConnection()
        case .failed:
            credentialLoadErrorMessage = String(
                localized: "SSH host key approval expired. Try again."
            )
            if securityApprovalRequest == request {
                securityApprovalRequest = nil
            }
        }
    }

    func loadCredentials() {
        do {
            credentials = try securityActions.loadCredentials(server)
            credentialLoadErrorMessage = nil
        } catch {
            credentials = nil
            credentialLoadErrorMessage = String(localized: "Failed to load credentials")
        }
    }

    func reconcileAutomaticReconnect() {
        reconnectCoordinator.reconcileAutomaticReconnect(
            for: paneId,
            sceneIsActive: foregroundSceneIsActive,
            automaticReconnectAllowed: automaticReconnectAllowed
        )
    }

    func retryConnection() {
        reconnectCoordinator.cancelAutomaticRetry(for: paneId)
        guard reconnectAttempt == nil else { return }
        guard !connectionState.isConnecting else { return }
        connectWatchdog.cancel()
        credentialLoadErrorMessage = nil
        operationNotice = nil
        if credentials?.isAuthorized(for: server) != true {
            credentials = nil
            loadCredentials()
            guard credentials != nil else { return }
        }
        tabManager.clearMoshFallbackDiagnostics(for: paneId)
        _ = reconnectCoordinator.request(
            for: paneId,
            requiresReadyNetwork: false
        )
    }

    private var foregroundSceneIsActive: Bool {
        #if os(iOS)
        let windowSceneIsActive = tabManager.terminalSurfaceStore
            .surface(for: paneId)?
            .isHostingSceneActive
        return TerminalSceneActivityPolicy.isActive(
            environmentIsActive: scenePhase == .active,
            windowSceneIsActive: windowSceneIsActive
        )
        #else
        return scenePhase == .active
        #endif
    }

    func startConnectWatchdog() {
        guard TerminalConnectionWatchdogPolicy.shouldMonitor(
            connectionState: connectionState,
            isReady: isReady,
            terminalExists: terminalExists,
            isAwaitingUserSelection: isAwaitingRemoteSessionSelection
        ) else {
            connectWatchdog.cancel()
            return
        }
        connectWatchdog.replace {
            guard !isAwaitingRemoteSessionSelection else { return }
            let stillConnecting = connectionState.isConnecting
            let stillConnectedWithoutTerminal = connectionState.isConnected && !isReady && !terminalExists
            guard stillConnecting || stillConnectedWithoutTerminal else { return }

            if stillConnectedWithoutTerminal {
                tabManager.updatePaneState(paneId, connectionState: .disconnected)
                retryConnection()
                return
            }

            if tabManager.transportCoordinator.hasLiveTransport(for: paneId), connectionState.isConnected {
                tabManager.updatePaneState(paneId, connectionState: .connected)
                return
            }

            let inFlight = tabManager.transportCoordinator.isTransportStartInFlight(for: paneId)
            if inFlight {
                // Keep polling while a shell start is still in flight so stale locks
                // and hung attempts are eventually surfaced to the user.
                startConnectWatchdog()
                return
            }

            tabManager.updatePaneState(
                paneId,
                connectionState: .failed(.reconnectTimedOut)
            )
        }
    }

    @MainActor
    func installMoshServerAndReconnect() async {
        guard !isInstallingMosh else { return }
        isInstallingMosh = true
        defer { isInstallingMosh = false }

        do {
            try await tabManager.transportCoordinator.installMoshServer(for: paneId)
            operationNotice = nil
            retryConnection()
        } catch {
            operationNotice = NoticeItem(
                id: "pane-mosh-install-error-\(paneId.uuidString)",
                lane: .bottomOperation,
                level: .error,
                leading: .icon("xmark.octagon.fill"),
                title: String(localized: "mosh-server install failed"),
                message: error.localizedDescription,
                dismissAction: { operationNotice = nil }
            )
        }
    }

    var voiceTriggerButton: some View {
        Button {
            onVoiceTrigger(.panel)
        } label: {
            Image(systemName: "mic.fill")
                .font(.system(size: 16, weight: .semibold))
                .padding(10)
                .background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .help(Text("Voice input (Command+Shift+M)"))
        .padding(14)
    }
}
