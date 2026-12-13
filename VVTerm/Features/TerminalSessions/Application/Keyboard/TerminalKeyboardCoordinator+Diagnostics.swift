import CoreGraphics
import Foundation
#if os(iOS)
import Combine
import os.log

extension TerminalKeyboardCoordinator {
    func logKeyboardNotification(
        name: String,
        object: String,
        beginFrame: CGRect?,
        endFrame: CGRect?,
        isLocal: Bool?,
        duration: TimeInterval?,
        curveRawValue: Int?
    ) {
        guard lifecycleLoggingEnabled else { return }
        let beginDescription = beginFrame?.debugDescription ?? "nil"
        let endDescription = endFrame?.debugDescription ?? "nil"
        let localDescription = isLocal.map { String($0) } ?? "nil"
        let durationDescription = duration.map { String($0) } ?? "nil"
        let curveDescription = curveRawValue.map { String($0) } ?? "nil"
        let terminalDescription = activeTerminal?
            .keyboardCoordinatorDiagnosticSnapshot()
            .lifecycleDescription ?? "noActiveTerminal=true"
        logger.info(
            "event=keyboardNotification name=\(name, privacy: .public) object=\(object, privacy: .public) begin=\(beginDescription, privacy: .public) end=\(endDescription, privacy: .public) local=\(localDescription, privacy: .public) duration=\(durationDescription, privacy: .public) curve=\(curveDescription, privacy: .public) \(terminalDescription, privacy: .public)"
        )
    }

    func logExplicitPresentationRequest() {
        guard lifecycleLoggingEnabled else { return }
        let terminalDescription = activeTerminal?
            .keyboardCoordinatorDiagnosticSnapshot()
            .lifecycleDescription ?? "noActiveTerminal=true"
        logger.info(
            "event=userRequestedShow userHidden=\(self.isUserHidden) keyboardVisible=\(self.isSoftwareKeyboardVisible) \(terminalDescription, privacy: .public)"
        )
    }

    func logNoActiveTerminal(inputSessionDesired: Bool, inputs: StateInputs) {
        guard lifecycleLoggingEnabled else { return }
        logger.info("command=none reason=\(self.syncScheduler.reason, privacy: .public) inputDesired=\(inputSessionDesired) noActiveTerminal=true viewActive=\(inputs.viewActive) inputEligible=\(inputs.activePaneInputEligible) windowAttached=\(inputs.activePaneWindowAttached) userHidden=\(inputs.userHidKeyboard) find=\(inputs.findNavigatorActive)")
    }

    func logAsyncRebuild(
        inputs: StateInputs,
        after: TerminalKeyboardCoordinatorDiagnosticSnapshot
    ) {
        guard lifecycleLoggingEnabled else { return }
        logger.info("command=refresh repair=asyncRebuild reason=\(self.syncScheduler.reason, privacy: .public) viewActive=\(inputs.viewActive) inputEligible=\(inputs.activePaneInputEligible) windowAttached=\(inputs.activePaneWindowAttached) userHidden=\(inputs.userHidKeyboard) find=\(inputs.findNavigatorActive) kbVisible=\(self.isSoftwareKeyboardVisible) \(after.lifecycleDescription, privacy: .public)")
    }

    func logDeferredRefresh(
        inputs: StateInputs,
        before: TerminalKeyboardCoordinatorDiagnosticSnapshot
    ) {
        guard lifecycleLoggingEnabled else { return }
        logger.info("command=refresh repair=deferred reason=\(self.syncScheduler.reason, privacy: .public) viewActive=\(inputs.viewActive) inputEligible=\(inputs.activePaneInputEligible) windowAttached=\(inputs.activePaneWindowAttached) userHidden=\(inputs.userHidKeyboard) find=\(inputs.findNavigatorActive) kbVisible=\(self.isSoftwareKeyboardVisible) \(before.lifecycleDescription, privacy: .public)")
    }

    func logSteady(
        inputSessionDesired: Bool,
        keyboardPresentationDesired: Bool,
        inputs: StateInputs,
        before: TerminalKeyboardCoordinatorDiagnosticSnapshot
    ) {
        guard lifecycleLoggingEnabled else { return }
        logger.info("command=steady reason=\(self.syncScheduler.reason, privacy: .public) inputDesired=\(inputSessionDesired) keyboardDesired=\(keyboardPresentationDesired) viewActive=\(inputs.viewActive) inputEligible=\(inputs.activePaneInputEligible) windowAttached=\(inputs.activePaneWindowAttached) userHidden=\(inputs.userHidKeyboard) find=\(inputs.findNavigatorActive) kbVisible=\(self.isSoftwareKeyboardVisible) \(before.lifecycleDescription, privacy: .public)")
    }

    func logVerifySuppressed(
        after: TerminalKeyboardCoordinatorDiagnosticSnapshot
    ) {
        guard lifecycleLoggingEnabled else { return }
        logger.info("command=verifySuppressed kbVisible=\(self.isSoftwareKeyboardVisible) \(after.lifecycleDescription, privacy: .public)")
    }

    func logCommand(
        inputSessionDesired: Bool,
        keyboardPresentationDesired: Bool,
        reason: String,
        inputs: StateInputs,
        before: TerminalKeyboardCoordinatorDiagnosticSnapshot,
        after: TerminalKeyboardCoordinatorDiagnosticSnapshot
    ) {
        guard lifecycleLoggingEnabled else { return }
        logger.info(
            "command=\(inputSessionDesired ? "acquire" : "release", privacy: .public) inputDesired=\(inputSessionDesired) keyboardDesired=\(keyboardPresentationDesired) reason=\(reason, privacy: .public) viewActive=\(inputs.viewActive) inputEligible=\(inputs.activePaneInputEligible) windowAttached=\(inputs.activePaneWindowAttached) userHidden=\(inputs.userHidKeyboard) find=\(inputs.findNavigatorActive) kbVisible=\(self.isSoftwareKeyboardVisible) before={\(before.lifecycleDescription, privacy: .public)} after={\(after.lifecycleDescription, privacy: .public)}"
        )
    }

    #if DEBUG
    var keyboardUITestPresentationVerificationPending: Bool {
        presentationVerifyTask != nil
    }

    func keyboardUITestReceiveKeyboardEndFrame(
        _ frame: CGRect?,
        isLocal: Bool
    ) {
        noteKeyboardEndFrame(
            frame,
            isLocal: isLocal,
            sourceScreenIdentifier: nil,
            animationDuration: nil,
            animationCurve: nil
        )
    }

    func keyboardUITestSetSoftwareKeyboardEndFrame(
        _ frame: CGRect?,
        isLocal: Bool = true
    ) {
        guard isLocal else {
            noteExternalKeyboardOwnership()
            return
        }
        guard Self.desiredKeyboardVisible(inputs: currentInputs) else {
            setSoftwareKeyboardPresentation(.hidden)
            return
        }
        let snapshot = activeTerminal?.keyboardCoordinatorDiagnosticSnapshot()
        let presentation: SoftwareKeyboardPresentation
        if let frame {
            presentation = Self.softwareKeyboardPresentation(
                for: frame,
                in: snapshot?.screenFrame ?? frame,
                minimumHeight: 0
            )
        } else {
            presentation = .hidden
        }
        if presentation.isVisible {
            hardwareKeyboardAttachedWhenShown = snapshot?.hasHardwareKeyboardAttached
        }
        setSoftwareKeyboardPresentation(presentation)
    }

    func keyboardUITestReceiveSoftwareKeyboardHidden() {
        handleLocalSoftwareKeyboardHidden(
            sourceScreenIdentifier: nil,
            animationDuration: nil,
            animationCurve: nil
        )
    }
    #endif
}
#endif
