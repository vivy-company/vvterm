import CoreGraphics
import Foundation
#if os(iOS)
import Combine
import os.log

extension TerminalKeyboardCoordinator {
    #if DEBUG
    nonisolated static var usesUITestKeyboardFrameSimulation: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-simulate-keyboard-frames")
    }
    #endif

    /// Whether the terminal should hold the text-input session (first
    /// responder). Hardware keyboards and the user's software-keyboard hidden
    /// preference are irrelevant here: key events need an active responder
    /// either way, and UIKit decides on its own whether the session also
    /// presents a software keyboard.
    nonisolated static func desiredInputSessionActive(inputs: StateInputs) -> Bool {
        inputs.inputMode == .direct && desiredPaneInputActive(inputs: inputs)
    }

    nonisolated static func desiredPaneInputActive(inputs: StateInputs) -> Bool {
        inputs.viewActive
            && inputs.activePaneInputEligible
            && inputs.activePaneWindowAttached
            && inputs.allowsLocalInputOwnership
            && !inputs.findNavigatorActive
    }

    /// A reconnecting pane may retain the existing input session only when
    /// the terminal recorded prior typing intent. This preserves responder
    /// ownership without making connection state and keyboard focus two
    /// competing sources of truth.
    nonisolated static func paneInputEligible(
        connectionState: ConnectionState,
        shouldRestoreOnReconnect: Bool
    ) -> Bool {
        switch connectionState {
        case .connected:
            return true
        case .connecting, .reconnecting:
            return shouldRestoreOnReconnect
        case .disconnected, .failed, .idle:
            return false
        }
    }

    nonisolated static func desiredKeyboardVisible(inputs: StateInputs) -> Bool {
        desiredInputSessionActive(inputs: inputs)
            && !inputs.userHidKeyboard
    }

    nonisolated static func presentationRefreshAction(
        keyboardPresentationDesired: Bool,
        refreshRequested: Bool,
        windowOwnsInput: Bool,
        softwareInputActive: Bool,
        softwareKeyboardSuppressed: Bool,
        softwareKeyboardVisible: Bool,
        presentationVerificationPending: Bool,
        refreshAttemptCount: Int,
        refreshAttemptLimit: Int
    ) -> PresentationRefreshAction {
        guard keyboardPresentationDesired,
              refreshRequested,
              windowOwnsInput,
              softwareInputActive,
              !softwareKeyboardSuppressed,
              !softwareKeyboardVisible,
              refreshAttemptCount < refreshAttemptLimit else {
            return .none
        }
        return presentationVerificationPending ? .deferUntilVerification : .rebuild
    }

    nonisolated static func visibleKeyboardFrame(
        _ frame: CGRect?,
        in screenFrame: CGRect?,
        minimumHeight: CGFloat = 100
    ) -> CGRect? {
        guard let frame,
              let screenFrame,
              !frame.isNull,
              !frame.isEmpty,
              !frame.isInfinite,
              !screenFrame.isNull,
              !screenFrame.isEmpty,
              !screenFrame.isInfinite else {
            return nil
        }
        let overlap = screenFrame.intersection(frame)
        guard !overlap.isNull, overlap.height >= max(minimumHeight, 0) else {
            return nil
        }
        return frame
    }

    nonisolated static func softwareKeyboardPresentation(
        for frame: CGRect?,
        in screenFrame: CGRect?,
        minimumHeight: CGFloat = 100
    ) -> SoftwareKeyboardPresentation {
        guard let visibleFrame = visibleKeyboardFrame(
            frame,
            in: screenFrame,
            minimumHeight: minimumHeight
        ), let screenFrame else {
            return .hidden
        }

        let overlap = screenFrame.intersection(visibleFrame)
        let edgeTolerance: CGFloat = 1
        let fillsBottomEdge = abs(overlap.maxY - screenFrame.maxY) <= edgeTolerance
        let fillsWidth = abs(overlap.minX - screenFrame.minX) <= edgeTolerance
            && abs(overlap.maxX - screenFrame.maxX) <= edgeTolerance
        return fillsBottomEdge && fillsWidth
            ? .docked(frame: visibleFrame)
            : .floating(frame: visibleFrame)
    }

    nonisolated static func keyboardNotificationMatchesActiveScreen(
        sourceScreenIdentifier: ObjectIdentifier?,
        activeScreenIdentifier: ObjectIdentifier?
    ) -> Bool {
        guard let sourceScreenIdentifier else {
            // Keyboard notification objects were nil before iOS 16.1.
            return true
        }
        return sourceScreenIdentifier == activeScreenIdentifier
    }

    func setActivePane(_ paneId: UUID?) {
        guard activePaneId != paneId else { return }
        hardwareKeyboardAttachedWhenShown = nil
        invalidateInputOwnershipGeneration()
        cancelPresentationVerify()
        // Presentation requests belong to the pane that was active when the
        // interaction occurred. A tab change must not transfer an explicit
        // software-keyboard command (or a stale automatic repair) elsewhere.
        pendingPresentationRequest = .none
        presentationRefreshAttemptCount = 0
        findNavigatorState = .inactive
        if let paneId,
           explicitPresentationRecovery?.paneId != paneId {
            explicitPresentationRecovery = nil
        }
        activePaneId = paneId
        if let paneId { hardwareKeyboardAttachmentDidChange(for: paneId) }
        markDirty(reason: "activePane")
    }

    func hardwareKeyboardAttachmentDidChange(for paneId: UUID) {
        guard activePaneId == paneId, let terminal = activeTerminal else { return }
        let snapshot = terminal.keyboardCoordinatorDiagnosticSnapshot()
        if activeInputMode == .direct, snapshot.hasHardwareKeyboardAttached {
            // Native composer notifications own chat keyboard intent and geometry.
            // A delayed attachment must correct an inferred hide, while an
            // explicit user hide remains authoritative.
            if keyboardVisibilityIntent == .observedHidden {
                keyboardVisibilityIntent = .automatic
            }
            if snapshot.isSoftwareKeyboardSuppressed {
                cancelPresentationVerify()
                setSoftwareKeyboardPresentation(.hidden, terminal: terminal)
            }
        }
        markDirty(reason: "hardwareKeyboardAttachment")
    }

    /// The pane identity can stay stable while SwiftUI replaces its platform
    /// terminal view. Reconcile that new input-session owner even when all
    /// published pane facts are unchanged, and discard repair work that was
    /// scoped to the terminal it replaced.
    func terminalProviderIdentityDidChange(for paneId: UUID) {
        if explicitPresentationRecovery?.paneId == paneId {
            explicitPresentationRecovery = nil
        }
        guard activePaneId == paneId else { return }
        hardwareKeyboardAttachedWhenShown = nil
        invalidateInputOwnershipGeneration()
        cancelPresentationVerify()
        pendingPresentationRequest = .none
        presentationRefreshAttemptCount = 0
        findNavigatorState = .inactive
        markDirty(reason: "terminalProviderIdentityChanged")
    }

    func setViewActive(_ active: Bool) {
        if !active {
            cancelPresentationVerify()
            detachAccessoryAndClearSoftwareKeyboardObservation()
            findNavigatorState = .inactive
        }
        guard viewActive != active else { return }
        viewActive = active
        markDirty(reason: "viewActive")
    }

    func setPaneInputEligible(_ eligible: Bool, for paneId: UUID) {
        guard paneInputEligibleById[paneId] != eligible else { return }
        if !eligible, activePaneId == paneId {
            cancelPresentationVerify()
        }
        paneInputEligibleById[paneId] = eligible
        markDirty(reason: "paneInputEligible")
    }

    func removePane(_ paneId: UUID) {
        composerInputs.removeValue(forKey: paneId)?.session?.setComposerInput(active: false, softwareKeyboardHidden: false)
        if explicitPresentationRecovery?.paneId == paneId {
            explicitPresentationRecovery = nil
        }
        switch inputDeactivationRecoveryState {
        case .pending(let recoveryPaneId), .recovering(let recoveryPaneId):
            if recoveryPaneId == paneId {
                inputDeactivationRecoveryState = .idle
            }
        case .idle:
            break
        }
        let didRemoveInputEligibility = paneInputEligibleById.removeValue(forKey: paneId) != nil
        let didRemoveWindow = paneWindowAttachedById.removeValue(forKey: paneId) != nil
        if activePaneId == paneId {
            cancelPresentationVerify()
            findNavigatorState = .inactive
            activePaneId = nil
            markDirty(reason: "removeActivePane")
        } else if didRemoveInputEligibility || didRemoveWindow {
            markDirty(reason: "removePane")
        }
    }

    /// Called only after the route verifies that the activated scene is the
    /// active terminal's own window scene. InputUI and other app scenes must
    /// not reset the repair budget or start a responder rebuild loop.
    func activeTerminalSceneDidActivate(for paneId: UUID) {
        guard activePaneId == paneId else { return }
        guard activeInputMode != .chat || activeTerminal?.keyboardCoordinatorDiagnosticSnapshot().windowIsKey == true else { return }
        if !activeTerminalSceneIsForeground || !inputOwnership.allowsLocalAcquisition {
            makeLocalInputOwnershipAvailable()
        }
        activeTerminalSceneIsForeground = true
        presentationRefreshAttemptCount = 0
        if let terminal = activeTerminal {
            let snapshot = terminal.keyboardCoordinatorDiagnosticSnapshot()
            terminal.refreshTerminalInputAccessoryAppearance()
            guard snapshot.windowAttached, snapshot.windowIsKey else {
                markDirty(reason: "sceneActivatedWithoutInputOwnership")
                return
            }
            reconcileSoftwareKeyboardPresentation(
                terminal: terminal,
                snapshot: snapshot
            )
            if snapshot.isSoftwareInputActive,
               !snapshot.isSoftwareKeyboardSuppressed {
                if Self.desiredKeyboardVisible(inputs: currentInputs),
                   !isSoftwareKeyboardVisible {
                    schedulePresentationVerify(
                        for: paneId,
                        terminal: terminal,
                        retryRequest: .automaticRefresh
                    )
                }
            } else {
                requestAutomaticPresentationRefresh()
            }
        }
        markDirty(reason: "sceneActivated")
    }

    /// Content protection and route sheets can finish after scene and window activation
    /// notifications have already been delivered. Replay scene recovery and
    /// require one responder-free turn so stale InputUI ownership cannot make
    /// repeated `becomeFirstResponder()` calls fail without rebuilding.
    func activeTerminalContentDidBecomeVisible(for paneId: UUID) {
        guard inputDeactivationRecoveryState.isPending(for: paneId),
              activePaneId == paneId,
              let terminal = activeTerminal else {
            return
        }
        inputDeactivationRecoveryState = .recovering(paneId: paneId)
        let snapshot = terminal.keyboardCoordinatorDiagnosticSnapshot()
        if Self.desiredKeyboardVisible(inputs: currentInputs),
           !snapshot.isSoftwareKeyboardSuppressed {
            // Deactivation suppresses the accessory before releasing
            // InputUI. Clear only that temporary suppression; an ordinary
            // scene activation must preserve its existing presentation state.
            terminal.setTerminalInputAccessorySuppressed(false)
        }
        activeTerminalSceneDidActivate(for: paneId)
        guard !isUserHidden else { return }
        guard !snapshot.isSoftwareKeyboardSuppressed else {
            if pendingPresentationRequest == .automaticRefresh {
                pendingPresentationRequest = .none
            }
            markDirty(reason: "inputPresentationAvailableWithSoftwareKeyboardSuppressed")
            return
        }
        cancelPresentationVerify()
        presentationRefreshAttemptCount = 0
        pendingPresentationRequest = .deactivationRecovery
        markDirty(reason: "inputPresentationAvailable")
    }

    func activeTerminalSceneWillDeactivate(for paneId: UUID) {
        guard activePaneId == paneId else { return }
        if inputDeactivationRecoveryState == .recovering(paneId: paneId) {
            inputDeactivationRecoveryState = .pending(paneId: paneId)
        }
        guard activeTerminalSceneIsForeground else { return }
        activeTerminalSceneIsForeground = false
        makeLocalInputOwnershipAvailable()
        cancelPresentationVerify()
        if pendingPresentationRequest == .automaticRefresh {
            pendingPresentationRequest = .none
        }
        explicitPresentationRecovery = nil
        // System overlays suspend Chat without changing the visible input layout.
        if activeInputMode != .chat { clearSoftwareKeyboardObservation() }
    }

    func activeTerminalWindowDidBecomeKey(for paneId: UUID) {
        guard activePaneId == paneId else { return }
        guard activeTerminalSceneIsForeground else { return }
        activeTerminalSceneDidActivate(for: paneId)
    }

    func setWindowAttached(_ attached: Bool, for paneId: UUID) {
        guard paneWindowAttachedById[paneId] != attached else { return }
        if !attached, activePaneId == paneId {
            cancelPresentationVerify()
        }
        paneWindowAttachedById[paneId] = attached
        markDirty(reason: "windowAttached")
    }
}
#endif
