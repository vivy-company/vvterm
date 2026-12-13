import Foundation
import Combine
import os.log

extension TerminalTabManager {
    // MARK: - Terminal Registry

    func registerTerminalSurface(_ terminal: any TerminalSurface, for paneId: UUID) {
        #if os(iOS)
        terminal.setLifecycleCallbacks(TerminalSurfaceLifecycleCallbacks(
            windowAttachmentChanged: { [weak self, weak terminal] _ in
                Task { @MainActor [weak self, weak terminal] in
                    guard let self, let terminal,
                          self.terminalSurfaceStore.isRegistered(
                            terminal,
                            for: paneId
                          ) else { return }
                    self.keyboardCoordinator.setWindowAttached(
                        terminal.isAttachedToWindow,
                        for: paneId
                    )
                }
            },
            directTouch: { [weak self, weak terminal] isFocusTap in
                guard let self, let terminal,
                      self.terminalSurfaceStore.isRegistered(
                        terminal,
                        for: paneId
                      ) else { return }
                self.keyboardCoordinator.setActivePane(paneId)
                self.keyboardCoordinator.directTouchOnTerminal(isFocusTap: isFocusTap)
            },
            keyboardAccessoryHideRequested: { [weak self] in
                self?.keyboardCoordinator.userRequestedHide()
            },
            hardwareKeyboardAttachmentChanged: { [weak self, weak terminal] in
                Task { @MainActor [weak self, weak terminal] in
                    guard let self, let terminal,
                          self.terminalSurfaceStore.isRegistered(terminal, for: paneId) else { return }
                    self.keyboardCoordinator.hardwareKeyboardAttachmentDidChange(for: paneId)
                }
            },
            findNavigatorVisibilityChanged: { [weak self, weak terminal] isVisible in
                guard let self, let terminal,
                      self.terminalSurfaceStore.isRegistered(
                        terminal,
                        for: paneId
                      ) else { return }
                self.setTerminalFindNavigatorVisible(isVisible, for: paneId)
                self.keyboardCoordinator.setFindNavigatorActive(isVisible, for: paneId)
            }
        ))
        #endif
        if !terminalSurfaceStore.isRegistered(terminal, for: paneId) {
            terminalSurfaceStore.surface(for: paneId)?.setProgressHandler(nil)
            terminalSurfaceStore.surface(for: paneId)?.terminalNotificationContext = nil
            presentationState.progress.clear(paneId)
        }
        let replacesRegisteredTerminal = terminalSurfaceStore.register(terminal, for: paneId)
        if let pane = sessionState.paneState(for: paneId) {
            terminal.terminalNotificationContext = TerminalNotificationContext(
                paneId: paneId, tabId: pane.tabId, serverId: pane.serverId
            )
        }
        terminal.setProgressHandler { [weak self, weak terminal] progress in
            guard let self, let terminal,
                  self.terminalSurfaceStore.isRegistered(terminal, for: paneId) else { return }
            self.presentationState.progress.apply(progress, for: paneId)
        }
        #if os(iOS)
        terminal.acceptsTerminalInput = sessionState.paneState(for: paneId)?.connectionState.isConnected == true
        // A replacement is commonly registered before UIKit attaches it.
        // Publish that fact before reconciling its new identity so the
        // coordinator cannot spend an acquisition or repair off-window.
        keyboardCoordinator.setWindowAttached(terminal.isAttachedToWindow, for: paneId)
        if replacesRegisteredTerminal {
            keyboardCoordinator.terminalProviderIdentityDidChange(for: paneId)
        }
        Task { @MainActor [weak self, weak terminal] in
            guard let self, let terminal,
                  self.terminalSurfaceStore.isRegistered(terminal, for: paneId) else { return }
            self.keyboardCoordinator.setWindowAttached(
                terminal.isAttachedToWindow,
                for: paneId
            )
            self.publishTerminalInputAvailability(for: paneId)
            self.setTerminalFindNavigatorVisible(terminal.isFindNavigatorVisible, for: paneId)
            self.keyboardCoordinator.setFindNavigatorActive(
                terminal.isFindNavigatorVisible,
                for: paneId
            )
        }
        #endif
    }

    @discardableResult
    func detachTerminalRegistration(
        for paneId: UUID
    ) -> (any TerminalSurface)? {
        terminalSurfaceStore.remove(for: paneId) { [self] terminal in
            prepareTerminalSurfaceRemoval(terminal, for: paneId)
        }
    }

    /// Unregister a dismantled platform view only if it is still the pane's
    /// registered terminal. SwiftUI may create its replacement before the old
    /// view's deferred teardown runs during window reconstruction.
    func unregisterTerminalSurface(
        _ terminal: any TerminalSurface,
        for paneId: UUID
    ) {
        terminalSurfaceStore.unregister(
            terminal,
            for: paneId,
            prepareForRemoval: { [self] current in
                prepareTerminalSurfaceRemoval(current, for: paneId)
            },
            cleanup: { $0.cleanup() }
        )
    }

    private func prepareTerminalSurfaceRemoval(
        _ terminal: any TerminalSurface,
        for paneId: UUID
    ) {
        terminal.setProgressHandler(nil)
        terminal.terminalNotificationContext = nil
        presentationState.progress.clear(paneId)
        #if os(iOS)
        terminal.setLifecycleCallbacks(nil)
        presentationState.removePane(paneId)
        keyboardCoordinator.setWindowAttached(false, for: paneId)
        keyboardCoordinator.removePane(paneId)
        #endif
    }

    func drainTerminalSurfaces() {
        terminalSurfaceStore.drain(
            prepareForRemoval: { [self] paneId, terminal in
                prepareTerminalSurfaceRemoval(terminal, for: paneId)
            },
            cleanup: { $0.cleanup() }
        )
    }

    #if os(iOS)
    private func setTerminalFindNavigatorVisible(_ isVisible: Bool, for paneId: UUID) {
        presentationState.setTerminalFindNavigatorVisible(isVisible, for: paneId)
    }
    #endif

    func setRemoteSessionLifecycleContext(
        _ context: RemoteSessionLifecycleContext?,
        for paneId: UUID
    ) {
        guard sessionState.paneState(for: paneId)?.remoteSessionResumeContext != context else { return }
        sessionState.updatePane(paneId, persist: true) {
            $0.remoteSessionResumeContext = context
        }
    }

    /// DEV-228 compatibility for the excluded SSHSFTPAdapter default provider.
    func sharedStatsClient(for serverId: UUID) -> SSHClient? {
        transportCoordinator.sharedStatsClient(for: serverId)
    }

    /// Clean up a pane (terminal + SSH)
    func cleanupPane(
        _ paneId: UUID,
        removedPaneState: TerminalPaneState? = nil,
        intent: TerminalTeardownIntent = .explicitClose
    ) {
        guard intent.removesPersistedDescriptor else {
            assertionFailure("Application termination must preserve the pane descriptor")
            return
        }
        let remoteSessionToKill = intent.terminatesManagedRemoteSession
            ? (removedPaneState?.remoteSessionStatus ?? remoteSessionCoordinator.status(for: paneId))
                .flatMap { remoteSessionCoordinator.managedSessionIdentifierToKill(for: paneId, status: $0) }
            : nil

        remoteSessionCoordinator.clearRuntimeState(for: paneId)
        reconnectCoordinator.removePane(paneId)
        richPasteRuntimeStore.removePane(paneId)
        detachTerminalRegistration(for: paneId)
        titleStore.removePane(paneId)

        transportCoordinator.removePane(
            paneId,
            deletingResumableState: intent.deletesResumableSessionState,
            killingManagedRemoteSession: remoteSessionToKill
        )
    }
}
