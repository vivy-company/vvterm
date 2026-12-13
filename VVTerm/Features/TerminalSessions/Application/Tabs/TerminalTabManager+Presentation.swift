import Foundation
import Combine
import os.log

extension TerminalTabManager {
    // MARK: - Pane State

    #if os(iOS)
    func publishTerminalInputAvailability(for paneId: UUID) {
        let connectionState = sessionState.paneState(for: paneId)?.connectionState ?? .idle
        let terminal = terminalSurfaceStore.surface(for: paneId)

        // Routing must be enabled before the coordinator can preserve or
        // reacquire the responder at the connected boundary.
        terminal?.acceptsTerminalInput = connectionState.isConnected
        keyboardCoordinator.setPaneInputEligible(
            TerminalKeyboardCoordinator.paneInputEligible(
                connectionState: connectionState,
                shouldRestoreOnReconnect: terminal?.shouldRestoreKeyboardFocusOnReconnect == true
            ),
            for: paneId
        )
    }
    #endif

    /// Update connection state for a pane
    func updatePaneState(_ paneId: UUID, connectionState: ConnectionState) {
        let clearedDisconnectReason = connectionState.isConnected
            && sessionState.paneState(for: paneId)?.disconnectReason != nil
        sessionState.updatePane(paneId, persist: clearedDisconnectReason) { paneState in
            paneState.connectionState = connectionState
            if connectionState.isConnected {
                paneState.disconnectReason = nil
                paneState.markConnectionEstablished()
            }
        }
        #if os(iOS)
        publishTerminalInputAvailability(for: paneId)
        #endif
        switch connectionState {
        case .connecting, .reconnecting:
            if sessionState.paneState(for: paneId)?.activeTransport != .eternalTerminal {
                setPaneTransport(.ssh, for: paneId)
            }
        case .disconnected, .failed:
            setPanePresentationOverrides(.empty, for: paneId)
            terminalSurfaceStore.surface(for: paneId)?.applyPresentationOverrides(.empty)
            if remoteSessionCoordinator.status(for: paneId) == .foreground {
                remoteSessionCoordinator.updateStatus(.background, for: paneId)
            }
        case .connected:
            dependencies.effects.recordSuccessfulConnection(paneId)
        case .idle:
            break
        }
        reconnectCoordinator.connectionStateDidChange(for: paneId)
    }

    func publishDetectedSystem(
        _ identity: RemoteSystemIdentity,
        detectedFor server: Server
    ) async {
        await dependencies.effects.publishDetectedSystem(server, identity)
    }

    func handleConnectionFailure(
        for paneId: UUID,
        failure: TerminalConnectionFailure
    ) {
        let requiresUserAction = !failure.allowsAutomaticReconnectRetry
        if requiresUserAction, sessionState.paneState(for: paneId)?.disconnectReason != nil {
            sessionState.updatePane(paneId, persist: true) { $0.disconnectReason = nil }
        }
        updatePaneState(paneId, connectionState: .failed(failure))
    }

    func handleShellEnd(for paneId: UUID, reason: TerminalShellEndReason) {
        handleShellEnd(for: paneId, reason: reason, ownership: nil)
    }

    func handleShellEnd(
        for paneId: UUID,
        reason: TerminalShellEndReason,
        ownership: TerminalTransportEndOwnership?
    ) {
        guard let paneState = sessionState.paneState(for: paneId) else { return }

        switch reason {
        case .remoteSessionTerminated(.managed), .remoteSessionTerminated(.managedBlock):
            guard let tab = sessionState.tab(
                id: paneState.tabId,
                for: paneState.serverId
            ) else {
                return
            }
            closePane(tab: tab, paneId: paneId, intent: .remoteSessionEnded)
            return

        case .remoteSessionDetached(let ownership):
            if ownership == .managed {
                remoteSessionCoordinator.confirmManagedSession(for: paneId)
            }
            sessionState.updatePane(paneId, persist: true) { $0.disconnectReason = .remoteSessionDetached }
            updatePaneState(paneId, connectionState: .disconnected)

        case .remoteSessionCreationFailed, .remoteSessionAttachFailed:
            remoteSessionCoordinator.clearAttachmentState(for: paneId)
            sessionState.updatePane(paneId, persist: true) { $0.disconnectReason = nil }
            remoteSessionCoordinator.updateStatus(.unknown, for: paneId)
            updatePaneState(
                paneId,
                connectionState: .failed(.remoteSessionStartupFailed)
            )

        case .remoteSessionTerminated(.external):
            sessionState.updatePane(paneId, persist: true) { $0.disconnectReason = .externalRemoteSessionTerminated }
            updatePaneState(paneId, connectionState: .disconnected)

        case .sessionEnded:
            sessionState.updatePane(paneId, persist: true) { $0.disconnectReason = .sessionEnded }
            updatePaneState(paneId, connectionState: .disconnected)

        case .standaloneStartupActionCompleted:
            sessionState.markStartupActionCompleted(for: paneId)
            updatePaneState(paneId, connectionState: .disconnected)

        case .transportInterrupted, .observationAmbiguous:
            sessionState.updatePane(paneId) { $0.disconnectReason = .transportInterrupted }
            updatePaneState(paneId, connectionState: .disconnected)
        }

        let transportCoordinator = transportCoordinator
        Task { [weak transportCoordinator] in
            switch ownership {
            case .ssh(let client, let shellId):
                await transportCoordinator?.unregisterSSHClient(
                    for: paneId,
                    ifOwnedBy: client,
                    shellId: shellId
                )
            case .eternalTerminal(let token):
                await transportCoordinator?.unregisterEternalTerminalRuntime(
                    for: paneId,
                    ifOwnedByToken: token
                )
            case nil:
                break
            }
        }
    }

    var hasConnectedPanes: Bool {
        sessionState.hasConnectedPanes
    }

    func updatePaneWorkingDirectory(_ paneId: UUID, rawDirectory: String) {
        guard let normalized = normalizeWorkingDirectory(rawDirectory) else { return }
        setPaneWorkingDirectory(normalized, for: paneId)
    }

    func updatePaneTitle(_ paneId: UUID, rawTitle: String) {
        guard sessionState.containsPane(paneId) else { return }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        setPaneTitle(title, for: paneId)
    }

    func setPaneTitleOverride(_ rawTitle: String?, for paneId: UUID) {
        guard sessionState.containsPane(paneId) else { return }
        let title = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        titleStore.setOverride(title.isEmpty ? nil : title, for: paneId)
    }

    func handleTerminalZoom(_ action: TerminalZoomAction, for paneId: UUID) -> TerminalZoomResult? {
        guard sessionState.containsPane(paneId) else { return nil }

        let currentOverrides = sessionState.presentationOverrides(for: paneId)
        let overrides = currentOverrides.applyingZoom(action)
        guard overrides != currentOverrides else {
            return TerminalZoomResult(
                presentationOverrides: currentOverrides,
                effectiveFontSize: currentOverrides.resolvedFontSize()
            )
        }
        setPanePresentationOverrides(overrides, for: paneId)
        sessionState.requestPersistence()
        terminalSurfaceStore.surface(for: paneId)?.applyPresentationOverrides(overrides)
        return TerminalZoomResult(
            presentationOverrides: overrides,
            effectiveFontSize: overrides.resolvedFontSize()
        )
    }

}

#if DEBUG
extension TerminalTabManager {
    /// Resets manager state for deterministic integration tests.
    func resetForTesting() async {
        let allPaneIds = sessionState.paneIds
            .union(transportCoordinator.ownedPaneIds)
        remoteSessionCoordinator.resetRuntimeState(for: allPaneIds)
        sessionState.resetForTesting()
        presentationState.reset()
        titleStore.reset()
        richPasteRuntimeStore.removeAll()
        #if os(iOS)
        keyboardCoordinator.setActivePane(nil)
        keyboardCoordinator.setViewActive(false)
        #endif
        drainTerminalSurfaces()
        reconnectCoordinator.reset()
        tabOpenAttemptsByServer.removeAll()
        await transportCoordinator.resetForTesting()
    }
}
#endif
