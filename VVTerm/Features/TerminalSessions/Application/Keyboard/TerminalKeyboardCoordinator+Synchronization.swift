import CoreGraphics
import Foundation
#if os(iOS)
import Combine
import os.log

extension TerminalKeyboardCoordinator {
    func markDirty(reason: String) {
        guard syncScheduler.request(reason: reason) else { return }
        scheduleSync()
    }

    private func scheduleSync() {
        DispatchQueue.main.async { [weak self] in
            self?.sync()
        }
    }

    func syncImmediately(reason: String) {
        _ = syncScheduler.request(reason: reason)
        sync()
    }

    private func sync() {
        guard let reason = syncScheduler.beginSync() else { return }
        // Native view registration can happen during SwiftUI updates. Publish
        // the resulting focus facts in the scheduled reconciliation instead.
        objectWillChange.send()
        defer {
            if syncScheduler.finishSync() {
                scheduleSync()
            }
        }

        // Keyboard geometry can queue a sync while its scene is becoming
        // inactive. Preserve that responder until activation or explicit
        // route deactivation; geometry alone must not release it.
        guard activeTerminalSceneIsForeground else { return }
        syncComposerInput()
        let inputs = currentInputs
        let inputSessionDesired = Self.desiredInputSessionActive(inputs: inputs)
        let keyboardPresentationDesired = Self.desiredKeyboardVisible(inputs: inputs)
        if !Self.desiredPaneInputActive(inputs: inputs) || inputs.userHidKeyboard {
            cancelPresentationVerify()
        }

        if let previousPaneId = lastManagedPaneId,
           previousPaneId != activePaneId,
           let previousTerminal = terminalProvider?(previousPaneId) {
            previousTerminal.setTerminalInputAcquisitionAllowed(false)
            let before = previousTerminal.keyboardCoordinatorDiagnosticSnapshot()
            let transfersDirectlyToActivePane = inputSessionDesired
                && activePaneId.flatMap { terminalProvider?($0) } != nil
            // UIKit can transfer first-responder ownership directly between
            // panes. Resigning first would tear down InputUI and immediately
            // rebuild it for the next pane.
            if before.isFirstResponder, !transfersDirectlyToActivePane {
                previousTerminal.releaseTerminalInput()
                makeLocalInputOwnershipAvailable()
                logCommand(
                    inputSessionDesired: false,
                    keyboardPresentationDesired: false,
                    reason: reason,
                    inputs: inputs,
                    before: before,
                    after: previousTerminal.keyboardCoordinatorDiagnosticSnapshot()
                )
            }
            lastManagedPaneId = nil
        }

        guard let activePaneId,
              let terminal = terminalProvider?(activePaneId) else {
            logNoActiveTerminal(inputSessionDesired: inputSessionDesired, inputs: inputs)
            return
        }
        lastManagedPaneId = activePaneId
        terminal.setTerminalInputAcquisitionAllowed(inputSessionDesired)

        // UIKit owns the selection interaction. Automatic focus repair must
        // not replace its text-input context, even if the keyboard is hidden.
        if Self.desiredPaneInputActive(inputs: inputs),
           terminal.keyboardCoordinatorDiagnosticSnapshot().hasNativeSelection,
           !pendingPresentationRequest.isExplicitSoftwareKeyboardRequest {
            cancelPresentationVerify()
            return
        }

        if inputSessionDesired {
            // The coordinator owns hide/show intent. A returning pane may
            // still hold its previous browse mode from before another pane
            // received an explicit Keyboard command.
            terminal.setSoftwareKeyboardHidden(inputs.userHidKeyboard)
        }

        if let recovery = explicitPresentationRecovery,
           recovery.paneId == activePaneId {
            if ObjectIdentifier(terminal) != recovery.terminalIdentifier {
                explicitPresentationRecovery = nil
            } else if recovery.phase == .rebuilding {
                logSteady(
                    inputSessionDesired: inputSessionDesired,
                    keyboardPresentationDesired: keyboardPresentationDesired,
                    inputs: inputs,
                    before: terminal.keyboardCoordinatorDiagnosticSnapshot()
                )
                return
            } else {
                let snapshot = terminal.keyboardCoordinatorDiagnosticSnapshot()
                guard keyboardPresentationDesired,
                      snapshot.windowAttached,
                      snapshot.windowIsKey else {
                    logSteady(
                        inputSessionDesired: inputSessionDesired,
                        keyboardPresentationDesired: keyboardPresentationDesired,
                        inputs: inputs,
                        before: snapshot
                    )
                    return
                }
                explicitPresentationRecovery = nil
                // The responder-free repair turn already completed before
                // entering this phase. Resume with a direct explicit force;
                // never start a second rebuild if focus returned meanwhile.
                pendingPresentationRequest = .forceSoftwareKeyboard(
                    repairActiveSession: false
                )
            }
        }

        let presentationRequest = pendingPresentationRequest
        let before = terminal.keyboardCoordinatorDiagnosticSnapshot()
        recordLocalInputOwnershipIfNeeded(
            snapshot: before
        )
        reconcileSoftwareKeyboardPresentation(
            terminal: terminal,
            snapshot: before
        )
        if keyboardPresentationDesired,
           presentationRequest.waitsForWindowOwnership,
           (!before.windowAttached || !before.windowIsKey) {
            // Keep user and content-protection recovery requests scoped to
            // this pane until its window can own InputUI.
            logSteady(
                inputSessionDesired: inputSessionDesired,
                keyboardPresentationDesired: keyboardPresentationDesired,
                inputs: inputs,
                before: before
            )
            return
        }
        if keyboardPresentationDesired || !presentationRequest.isExplicitSoftwareKeyboardRequest {
            pendingPresentationRequest = .none
        }

        if keyboardPresentationDesired,
           presentationRequest == .deactivationRecovery,
           !before.isSoftwareKeyboardSuppressed {
            beginInputSessionReacquisition(
                for: activePaneId,
                terminal: terminal,
                presentationRequest: presentationRequest
            )
            let after = terminal.keyboardCoordinatorDiagnosticSnapshot()
            logAsyncRebuild(inputs: inputs, after: after)
            return
        }

        if keyboardPresentationDesired,
           case .forceSoftwareKeyboard(let repairActiveSession) = presentationRequest {
            let requiresFindRepair = findNavigatorState.requiresTerminalRepair
            if repairActiveSession,
               before.windowAttached,
               before.windowIsKey,
               (requiresFindRepair
                    || before.isSoftwareInputActive) {
                // The explicit request recorded that the active session had
                // no keyboard. A stale layout-guide frame can appear before
                // this queued sync; it must not cancel the one capped repair.
                beginInputSessionReacquisition(
                    for: activePaneId,
                    terminal: terminal,
                    presentationRequest: presentationRequest
                )
                logCommand(
                    inputSessionDesired: inputSessionDesired,
                    keyboardPresentationDesired: keyboardPresentationDesired,
                    reason: reason,
                    inputs: inputs,
                    before: before,
                    after: terminal.keyboardCoordinatorDiagnosticSnapshot()
                )
                return
            }

            let after = acquireTerminalInput(
                terminal,
                for: activePaneId,
                presentationRequest: presentationRequest,
                retryPresentationAfterVerification: presentationRequest == .none
                    ? nil
                    : presentationRequest
            )
            logCommand(
                inputSessionDesired: inputSessionDesired,
                keyboardPresentationDesired: keyboardPresentationDesired,
                reason: reason,
                inputs: inputs,
                before: before,
                after: after
            )
            return
        }

        let refreshRequested = presentationRequest == .automaticRefresh
        // Compare against the software input session, not the combined
        // responder state: the view can hold first responder for native
        // selection, which must not read as "keyboard is up".
        guard before.isSoftwareInputActive != inputSessionDesired else {
            let refreshAction = Self.presentationRefreshAction(
                keyboardPresentationDesired: keyboardPresentationDesired,
                refreshRequested: refreshRequested,
                windowOwnsInput: before.windowAttached && before.windowIsKey,
                softwareInputActive: before.isSoftwareInputActive,
                softwareKeyboardSuppressed: before.isSoftwareKeyboardSuppressed,
                softwareKeyboardVisible: isSoftwareKeyboardVisible,
                presentationVerificationPending: presentationVerifyTask != nil,
                refreshAttemptCount: presentationRefreshAttemptCount,
                refreshAttemptLimit: presentationRefreshAttemptLimit
            )
            switch refreshAction {
            case .deferUntilVerification:
                requestAutomaticPresentationRefresh()
                logDeferredRefresh(inputs: inputs, before: before)
                return
            case .rebuild:
                // The session is active but no keyboard is up. Either the
                // presentation silently failed or a hardware keyboard is
                // suppressing it; rebuild once for the former, then the
                // verifier folds away the native accessory if UIKit still
                // withholds a real keyboard frame.
                beginInputSessionReacquisition(
                    for: activePaneId,
                    terminal: terminal,
                    presentationRequest: .automaticRefresh
                )
                let after = terminal.keyboardCoordinatorDiagnosticSnapshot()
                logAsyncRebuild(inputs: inputs, after: after)
                return
            case .none:
                break
            }
            logSteady(
                inputSessionDesired: inputSessionDesired,
                keyboardPresentationDesired: keyboardPresentationDesired,
                inputs: inputs,
                before: before
            )
            return
        }

        if inputSessionDesired {
            if inputs.userHidKeyboard {
                terminal.focusTerminalInputWithoutShowingSoftwareKeyboard()
            } else {
                _ = acquireTerminalInput(
                    terminal,
                    for: activePaneId,
                    presentationRequest: presentationRequest,
                    retryPresentationAfterVerification: presentationRequest == .none
                        ? nil
                        : presentationRequest
                )
            }
        } else {
            terminal.releaseTerminalInput()
            if inputOwnership.allowsLocalAcquisition {
                makeLocalInputOwnershipAvailable()
            }
        }

        let after = terminal.keyboardCoordinatorDiagnosticSnapshot()
        recordLocalInputOwnershipIfNeeded(
            snapshot: after
        )
        logCommand(
            inputSessionDesired: inputSessionDesired,
            keyboardPresentationDesired: keyboardPresentationDesired,
            reason: reason,
            inputs: inputs,
            before: before,
            after: after
        )

        if keyboardPresentationDesired,
           after.isSoftwareInputActive,
           !isSoftwareKeyboardVisible {
            if presentationVerifyTask == nil {
                schedulePresentationVerify(
                    for: activePaneId,
                    terminal: terminal,
                    retryRequest: presentationRequest == .none ? nil : presentationRequest
                )
            }
        } else {
            cancelPresentationVerify()
            if !inputSessionDesired {
                presentationRefreshAttemptCount = 0
            }
        }
    }
}
#endif
