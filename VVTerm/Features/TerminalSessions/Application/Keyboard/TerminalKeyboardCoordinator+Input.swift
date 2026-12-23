import CoreGraphics
import Foundation
#if os(iOS)
import Combine
import os.log

extension TerminalKeyboardCoordinator {
    func registerComposerInput(_ session: any TerminalComposerInputSession, for paneId: UUID) {
        guard composerInputs[paneId]?.session !== session else { return }
        if activePaneId == paneId { cancelPresentationVerify() }
        composerInputs[paneId]?.session?.setComposerInput(active: false, softwareKeyboardHidden: false)
        composerInputs[paneId] = ComposerInput(session: session)
        markDirty(reason: "composerAttached")
    }

    func unregisterComposerInput(_ session: any TerminalComposerInputSession, for paneId: UUID) {
        guard composerInputs[paneId]?.session === session else { return }
        if activePaneId == paneId { cancelPresentationVerify() }
        session.setComposerInput(active: false, softwareKeyboardHidden: false)
        composerInputs.removeValue(forKey: paneId)
    }

    func insertComposerText(_ text: String, for paneId: UUID) {
        guard activeInputMode == .chat, canSubmitComposedInput(for: paneId) else { return }
        composerInputs[paneId]?.session?.insertComposerText(text)
    }

    func composerInputAvailabilityDidChange() { markDirty(reason: "composerAvailability") }

    func isComposerVisible(for paneId: UUID) -> Bool {
        // A route modal releases input ownership without ending the editor's
        // lifetime. Keep that pane mounted until its input can return.
        let retainsEditor = activePaneId == nil && inputDeactivationRecoveryState.isPending(for: paneId)
        return (activePaneId == paneId || retainsEditor)
            && inputModeProvider?(paneId) == .chat && (viewActive || retainsEditor)
            && paneInputEligibleById[paneId] == true && !findNavigatorState.isActive
    }

    nonisolated static func desiredComposerInputActive(inputs: StateInputs) -> Bool {
        inputs.inputMode == .chat && desiredPaneInputActive(inputs: inputs)
    }

    var activeComposerInput: (any TerminalComposerInputSession)? {
        activePaneId.flatMap { composerInputs[$0]?.session }
    }

    func syncComposerInput() {
        let active = Self.desiredComposerInputActive(inputs: currentInputs)
        // UIKit can transfer directly only while the outgoing responder is still owned.
        // Acquire the attached incoming editor before releasing the other tab's editor.
        if let session = activeComposerInput,
           !(active && session.allowsComposerFocus && presentationVerifyTask != nil) {
            session.setComposerInput(active: active, softwareKeyboardHidden: isUserHidden)
        }
        for (paneId, input) in composerInputs where paneId != activePaneId {
            input.session?.setComposerInput(active: false, softwareKeyboardHidden: isUserHidden)
        }
    }

    func releaseComposerInputs() {
        for input in composerInputs.values {
            input.session?.setComposerInput(active: false, softwareKeyboardHidden: false)
        }
    }

    var activeInputMode: TerminalInputMode {
        activePaneId.flatMap { inputModeProvider?($0) } ?? .direct
    }

    func composerModeDidChange(for paneId: UUID) {
        guard activePaneId == paneId else { return }
        objectWillChange.send()
        cancelPresentationVerify()
        pendingPresentationRequest = .none
        explicitPresentationRecovery = nil
        if inputModeProvider?(paneId) == .chat {
            terminalProvider?(paneId)?.setTerminalInputAcquisitionAllowed(false)
            terminalProvider?(paneId)?.releaseTerminalInput()
        }
        markDirty(reason: "composerMode")
    }

    func canSubmitComposedInput(for paneId: UUID) -> Bool {
        guard activePaneId == paneId else { return false }
        let inputs = currentInputs
        // Explicit submission does not acquire the terminal's keyboard. The
        // composer or a recently dismissed picker can own that keyboard.
        return activeTerminalSceneIsForeground
            && inputs.viewActive
            && inputs.activePaneInputEligible
            && inputs.activePaneWindowAttached
            && !inputs.findNavigatorActive
    }

    func setFindNavigatorActive(_ active: Bool, for paneId: UUID) {
        guard activePaneId == paneId else { return }
        guard findNavigatorState.isActive != active else { return }
        if active {
            cancelPresentationVerify()
            let terminalKeyboardWasMissing = findNavigatorState.requiresTerminalRepair
                || (Self.desiredKeyboardVisible(inputs: currentInputs)
                    && !isSoftwareKeyboardVisible)
            findNavigatorState = .active(
                terminalKeyboardWasMissing: terminalKeyboardWasMissing
            )
        } else if case .active(let terminalKeyboardWasMissing) = findNavigatorState {
            findNavigatorState = terminalKeyboardWasMissing
                ? .terminalRepairPending
                : .inactive
        }
        markDirty(reason: "findNavigator")
    }

    /// Removes UIKit input ownership before a shield or route modal appears.
    /// A scheduled reconciliation can run too late because the keyboard
    /// belongs to a separate system scene.
    func deactivateInputImmediately(
        reason: ImmediateDeactivationReason = .contentProtection
    ) {
        if let paneId = activePaneId ?? lastManagedPaneId {
            inputDeactivationRecoveryState = .pending(paneId: paneId)
        }
        releaseComposerInputs()
        // Capture both identities before clearing route ownership. A native
        // responder can exist before the first scheduled reconciliation.
        let paneIds = Set([activePaneId, lastManagedPaneId].compactMap { $0 })
        pendingPresentationRequest = .none
        explicitPresentationRecovery = nil
        activePaneId = nil
        viewActive = false
        findNavigatorState = .inactive
        lastManagedPaneId = nil
        cancelPresentationVerify()
        makeLocalInputOwnershipAvailable()
        for paneId in paneIds {
            guard let terminal = terminalProvider?(paneId) else { continue }
            terminal.setTerminalInputAcquisitionAllowed(false)
            let snapshot = terminal.keyboardCoordinatorDiagnosticSnapshot()
            if snapshot.isFirstResponder || snapshot.isSoftwareInputActive {
                terminal.releaseTerminalInput()
            }
            terminal.setTerminalInputAccessorySuppressed(true)
        }
        clearSoftwareKeyboardObservation()
        syncImmediately(reason: reason.rawValue)
    }

    /// Navigation must not synchronously ask UIKit/InputUI to tear down its
    /// responder scene. SwiftUI removes the terminal from the window as part
    /// of the pop; forgetting coordinator ownership first prevents any queued
    /// reconciliation from calling `resignFirstResponder()` on the Back path.
    func relinquishRouteOwnershipForNavigation() {
        for input in composerInputs.values { input.session?.preventComposerInputAcquisition() }
        pendingPresentationRequest = .none
        inputDeactivationRecoveryState = .idle
        explicitPresentationRecovery = nil
        activePaneId = nil
        viewActive = false
        findNavigatorState = .inactive
        lastManagedPaneId = nil
        makeLocalInputOwnershipAvailable()
        cancelPresentationVerify()
        softwareKeyboardPresentation = .hidden
        syncScheduler.cancel(reason: "routeNavigation")
    }

    func inputDeactivationRecoveryIsPending(for paneId: UUID) -> Bool {
        inputDeactivationRecoveryState.isPending(for: paneId)
    }

    func userRequestedHide() {
        hideSoftwareKeyboard(intent: .userHidden)
    }

    func hideSoftwareKeyboard(intent: KeyboardVisibilityIntent) {
        pendingPresentationRequest = .none
        explicitPresentationRecovery = nil
        cancelPresentationVerify()
        // Republish even when the stored value is already true so a route whose
        // recovery controls missed an earlier update is forced to render them.
        keyboardVisibilityIntent = intent
        markDirty(reason: "userHide")
    }

    func userRequestedKeyboardCommand() {
        if activeInputMode == .chat, !findNavigatorState.isActive, !isUserHidden,
           isSoftwareKeyboardVisible {
            userRequestedHide()
        } else {
            userRequestedShow()
        }
    }

    func userRequestedShow() {
        cancelPresentationVerify()
        claimLocalInputOwnershipForExplicitInteraction()
        logExplicitPresentationRequest()
        if explicitPresentationRecovery?.phase == .waitingForActivation {
            explicitPresentationRecovery = nil
        }
        let requiresFindRepair = findNavigatorState.requiresTerminalRepair
        let activeInputNeedsRepair = activeTerminal?
            .keyboardCoordinatorDiagnosticSnapshot()
            .isSoftwareInputActive == true
        if keyboardVisibilityIntent == .observedHidden, !isSoftwareKeyboardVisible {
            // Browse mode currently hides both views. Keep the toolbar detached
            // until UIKit confirms a keyboard frame during the new request.
            activeTerminal?.setTerminalInputAccessorySuppressed(true)
        }
        pendingPresentationRequest = .forceSoftwareKeyboard(
            repairActiveSession: requiresFindRepair
                || (!isUserHidden && activeInputNeedsRepair)
        )
        // The repair cap stops AUTOMATIC rebuild loops (e.g. against a
        // hardware keyboard's legitimate suppression, which can exhaust it);
        // an explicit user action re-arms it, otherwise returning from
        // mirroring leaves taps unable to re-present the keyboard.
        presentationRefreshAttemptCount = 0
        if isUserHidden {
            keyboardVisibilityIntent = .automatic
        }
        markDirty(reason: "userShow")
    }

    func directTouchOnTerminal(isFocusTap: Bool = false) {
        guard let terminal = activeTerminal else {
            return
        }
        let snapshot = terminal.keyboardCoordinatorDiagnosticSnapshot()
        guard activeTerminalSceneIsForeground,
              snapshot.windowAttached,
              snapshot.windowIsKey else {
            return
        }
        claimLocalInputOwnershipForExplicitInteraction()
        if activeInputMode == .chat {
            if isFocusTap { userRequestedHide() }
            return
        }
        guard !isUserHidden, !isSoftwareKeyboardVisible else { return }
        requestAutomaticPresentationRefresh()
        // See userRequestedShow: user actions get a fresh repair budget.
        presentationRefreshAttemptCount = 0
        markDirty(reason: "directTouch")
    }

    private func claimLocalInputOwnershipForExplicitInteraction() {
        guard !inputOwnership.allowsLocalAcquisition,
              activeTerminalSceneIsForeground,
              let terminal = activeTerminal else {
            return
        }
        let snapshot = terminal.keyboardCoordinatorDiagnosticSnapshot()
        guard snapshot.windowAttached, snapshot.windowIsKey else { return }
        makeLocalInputOwnershipAvailable()
        markDirty(reason: "explicitLocalInteraction")
    }
}
#endif
