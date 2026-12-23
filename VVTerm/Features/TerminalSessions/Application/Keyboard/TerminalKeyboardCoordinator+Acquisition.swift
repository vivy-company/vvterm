import CoreGraphics
import Foundation
#if os(iOS)
import Combine
import os.log

extension TerminalKeyboardCoordinator {
    /// UIKit must observe a responder-free runloop turn before a dead input
    /// scene can be recreated. The terminal owns that UIKit timing detail;
    /// this coordinator retains ownership of *whether* the same terminal may
    /// reacquire input after the asynchronous boundary.
    func beginInputSessionReacquisition(
        for paneId: UUID,
        terminal: any TerminalKeyboardInputSession,
        presentationRequest: PresentationRequest
    ) {
        let ownershipGeneration = inputOwnership.generation
        guard presentationRefreshAttemptCount < presentationRefreshAttemptLimit else {
            pendingPresentationRequest = .none
            suppressAccessory(for: terminal)
            return
        }
        if findNavigatorState.requiresTerminalRepair {
            findNavigatorState = .inactive
        }
        let explicitRecovery: ExplicitPresentationRecovery?
        if presentationRequest.isExplicitSoftwareKeyboardRequest {
            let recovery = ExplicitPresentationRecovery(
                paneId: paneId,
                terminalIdentifier: ObjectIdentifier(terminal),
                phase: .rebuilding
            )
            explicitPresentationRecovery = recovery
            explicitRecovery = recovery
        } else {
            explicitRecovery = nil
        }
        terminal.releaseTerminalInputForReacquisition { [weak self] in
            guard let self else { return }
            guard self.activeTerminalSceneIsForeground,
                  self.inputOwnership.allowsLocalAcquisition else {
                return
            }
            guard self.inputOwnership.generation == ownershipGeneration else {
                // Losing this window while an explicit repair is in flight
                // invalidates the callback's responder authority, but not the
                // user's request. Resume through normal reconciliation only
                // if the same request still exists and ownership is local.
                if var explicitRecovery,
                   self.explicitPresentationRecovery == explicitRecovery {
                    explicitRecovery.phase = .waitingForActivation
                    self.explicitPresentationRecovery = explicitRecovery
                    self.markDirty(reason: "inputReacquisitionGenerationChanged")
                }
                return
            }
            guard let activeTerminal = self.terminalProvider?(paneId),
                  activeTerminal === terminal else {
                if let explicitRecovery,
                   self.explicitPresentationRecovery == explicitRecovery {
                    self.explicitPresentationRecovery = nil
                }
                self.markDirty(reason: "inputReacquisitionOwnershipChanged")
                return
            }

            if terminal.keyboardCoordinatorDiagnosticSnapshot().hasNativeSelection,
               !presentationRequest.isExplicitSoftwareKeyboardRequest { return }

            if var explicitRecovery {
                guard self.explicitPresentationRecovery == explicitRecovery else {
                    return
                }
                if self.pendingPresentationRequest.isExplicitSoftwareKeyboardRequest {
                    self.explicitPresentationRecovery = nil
                    self.markDirty(reason: "inputReacquisitionSuperseded")
                    return
                }
                if self.pendingPresentationRequest == .automaticRefresh {
                    self.pendingPresentationRequest = .none
                }

                let inputs = self.currentInputs
                let snapshot = terminal.keyboardCoordinatorDiagnosticSnapshot()
                guard self.activePaneId == paneId,
                      Self.desiredKeyboardVisible(inputs: inputs),
                      snapshot.windowAttached,
                      snapshot.windowIsKey else {
                    explicitRecovery.phase = .waitingForActivation
                    self.explicitPresentationRecovery = explicitRecovery
                    return
                }

                self.explicitPresentationRecovery = nil
                _ = self.acquireTerminalInput(
                    terminal,
                    for: paneId,
                    presentationRequest: presentationRequest,
                    retryPresentationAfterVerification: nil
                )
                return
            }

            guard self.activePaneId == paneId else {
                self.markDirty(reason: "inputReacquisitionOwnershipChanged")
                return
            }

            // Any pending request was created after this asynchronous reset
            // began. Let the normal reconciliation consume that newer intent
            // instead of spending its attempt budget with stale policy.
            guard self.pendingPresentationRequest == .none else {
                self.markDirty(reason: "inputReacquisitionSuperseded")
                return
            }

            let inputs = self.currentInputs
            guard Self.desiredKeyboardVisible(inputs: inputs) else {
                self.markDirty(reason: "inputReacquisitionNoLongerDesired")
                return
            }
            let snapshot = terminal.keyboardCoordinatorDiagnosticSnapshot()
            guard snapshot.windowAttached, snapshot.windowIsKey else { return }
            guard !snapshot.isSoftwareInputActive else {
                self.schedulePresentationVerify(for: paneId, terminal: terminal)
                return
            }

            _ = self.acquireTerminalInput(
                terminal,
                for: paneId,
                presentationRequest: presentationRequest,
                retryPresentationAfterVerification: nil
            )
        }
    }

    @discardableResult
    func acquireTerminalInput(
        _ terminal: any TerminalKeyboardInputSession,
        for paneId: UUID,
        presentationRequest: PresentationRequest,
        retryPresentationAfterVerification: PresentationRequest?
    ) -> TerminalKeyboardCoordinatorDiagnosticSnapshot {
        if presentationRequest == .none {
            // A new ownership session (for example, Find relinquishing its
            // responder) gets a fresh repair budget. Only presentation
            // retries are capped; ordinary input ownership must never be
            // refused because an earlier keyboard scene failed to appear.
            presentationRefreshAttemptCount = 0
        } else {
            guard presentationRefreshAttemptCount < presentationRefreshAttemptLimit else {
                pendingPresentationRequest = .none
                suppressAccessory(for: terminal)
                return terminal.keyboardCoordinatorDiagnosticSnapshot()
            }
            presentationRefreshAttemptCount += 1
        }

        switch presentationRequest {
        case .forceSoftwareKeyboard:
            _ = terminal.forceSoftwareKeyboardInput()
        case .none, .automaticRefresh, .deactivationRecovery:
            _ = terminal.acquireTerminalInput()
        }

        let after = terminal.keyboardCoordinatorDiagnosticSnapshot()
        recordLocalInputOwnershipIfNeeded(
            snapshot: after
        )
        reconcileSoftwareKeyboardPresentation(
            terminal: terminal,
            snapshot: after
        )
        finishInputAcquisition(
            paneId: paneId,
            terminal: terminal,
            presentationRequest: presentationRequest,
            retryPresentationAfterVerification: retryPresentationAfterVerification,
            acquired: after.isSoftwareInputActive
        )
        return after
    }

    private func finishInputAcquisition(
        paneId: UUID,
        terminal: any TerminalKeyboardInputSession,
        presentationRequest: PresentationRequest,
        retryPresentationAfterVerification: PresentationRequest?,
        acquired: Bool
    ) {
        guard acquired else {
            cancelPresentationVerify()
            guard Self.desiredKeyboardVisible(inputs: currentInputs) else {
                pendingPresentationRequest = .none
                markDirty(reason: "inputAcquisitionNoLongerDesired")
                return
            }

            let retryRequest = presentationRequest == .none
                ? PresentationRequest.automaticRefresh
                : presentationRequest
            if presentationRefreshAttemptCount < presentationRefreshAttemptLimit {
                if pendingPresentationRequest == .none || pendingPresentationRequest == retryRequest {
                    pendingPresentationRequest = retryRequest
                }
                markDirty(reason: "inputAcquisitionFailed")
            } else {
                if pendingPresentationRequest == retryRequest {
                    pendingPresentationRequest = .none
                }
                suppressAccessory(for: terminal)
            }
            return
        }

        if terminal.keyboardCoordinatorDiagnosticSnapshot().isSoftwareKeyboardSuppressed {
            cancelPresentationVerify()
            return
        }

        if isSoftwareKeyboardVisible {
            terminal.setTerminalInputAccessorySuppressed(false)
        } else {
            schedulePresentationVerify(
                for: paneId,
                terminal: terminal,
                retryRequest: retryPresentationAfterVerification
            )
        }
    }

    /// UIKit can accept the input session while legitimately withholding the
    /// software keyboard (hardware keyboard, iPhone Mirroring), or while a
    /// hosted keyboard scene is temporarily broken. Settle both cases by
    /// folding the accessory if no real keyboard frame arrives. A refresh
    /// requested while presentation is still in flight waits for this check;
    /// only a settled failure gets one rebuild. That preserves the "tap once
    /// after mirroring" repair path without restarting a keyboard animation.
    func schedulePresentationVerify(
        for paneId: UUID,
        terminal: any TerminalKeyboardInputSession,
        retryRequest: PresentationRequest? = nil,
        layoutSource: PresentationVerificationLayoutSource = .currentLayoutFrame
    ) {
        let ownershipGeneration = inputOwnership.generation
        let inputMode = activeInputMode
        let composer = activeComposerInput
        presentationVerifyTask?.cancel()
        presentationVerifyTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } catch {
                return
            }
            guard let self else { return }
            self.presentationVerifyTask = nil
            guard self.inputOwnership.generation == ownershipGeneration,
                  self.activeTerminalSceneIsForeground,
                  self.inputOwnership.allowsLocalAcquisition,
                  self.activePaneId == paneId,
                  self.activeInputMode == inputMode,
                  let activeTerminal = self.terminalProvider?(paneId),
                  activeTerminal === terminal else { return }
            let snapshot = terminal.keyboardCoordinatorDiagnosticSnapshot()
            guard inputMode == .chat || !snapshot.hasNativeSelection else { return }
            if layoutSource.reconcilesLayoutFrameAtDeadline {
                self.reconcileSoftwareKeyboardPresentation(
                    terminal: terminal,
                    snapshot: snapshot
                )
            }
            guard !self.isSoftwareKeyboardVisible else { return }
            let inputs = self.currentInputs
            guard Self.desiredPaneInputActive(inputs: inputs), !inputs.userHidKeyboard,
                  snapshot.windowAttached, snapshot.windowIsKey else { return }
            switch inputMode {
            case .direct:
                guard snapshot.isSoftwareInputActive, !snapshot.isSoftwareKeyboardSuppressed else { return }
            case .chat:
                guard let composer, self.activeComposerInput === composer,
                      composer.allowsComposerFocus else { return }
            }
            if inputMode == .direct {
                if self.pendingPresentationRequest != .none {
                    self.markDirty(reason: "presentationUnverified")
                    return
                }
                if let retryRequest,
                   self.presentationRefreshAttemptCount < self.presentationRefreshAttemptLimit {
                    // If Show Keyboard acquired input but UIKit never presented
                    // it, spend the one retry on a fresh input session. Hardware
                    // can legitimately keep the software keyboard hidden.
                    if retryRequest.isExplicitSoftwareKeyboardRequest, !snapshot.hasHardwareKeyboardAttached {
                        self.pendingPresentationRequest = .forceSoftwareKeyboard(repairActiveSession: true)
                    } else {
                        self.pendingPresentationRequest = retryRequest
                    }
                    self.markDirty(reason: "presentationUnverified")
                    return
                }
            }
            // Hardware can suppress even an explicitly requested software
            // keyboard. Only an ordinary direct-input hide without hardware
            // establishes browse intent; chat retains its native dismissal policy.
            if case let .observedDismissal(hardwareKeyboardWasAttached) = layoutSource,
               snapshot.hasHardwareKeyboardAttached == hardwareKeyboardWasAttached,
               inputMode == .chat || !hardwareKeyboardWasAttached {
                self.hideSoftwareKeyboard(intent: .observedHidden)
                return
            }
            if inputMode == .chat {
                self.markDirty(reason: "composerDismissalCancelled")
                return
            }
            // Settled with an active session and no keyboard: hardware mode
            // or a failed software-keyboard presentation. Keep the responder
            // for hardware keys, but remove the accessory until a real
            // software keyboard frame arrives or the user tries focus again.
            self.suppressAccessory(for: terminal)
            let after = terminal.keyboardCoordinatorDiagnosticSnapshot()
            self.logVerifySuppressed(after: after)
        }
    }

    func cancelPresentationVerify() {
        presentationVerifyTask?.cancel()
        presentationVerifyTask = nil
    }
}
#endif
