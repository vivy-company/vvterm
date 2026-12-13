import CoreGraphics
import Foundation
#if os(iOS)
import Combine
import os.log

extension TerminalKeyboardCoordinator {
    func noteKeyboardEndFrame(
        _ frame: CGRect?,
        isLocal: Bool?,
        sourceScreenIdentifier: ObjectIdentifier?,
        animationDuration: TimeInterval?,
        animationCurve: TerminalKeyboardAnimationCurve?
    ) {
        guard isLocal != false else {
            noteExternalKeyboardOwnership()
            return
        }
        #if DEBUG
        guard !Self.usesUITestKeyboardFrameSimulation else { return }
        #endif
        guard activeTerminalSceneIsForeground,
              inputOwnership.allowsLocalAcquisition,
              viewActive,
              let frame,
              let terminal = activeTerminal else { return }
        let snapshot = terminal.keyboardCoordinatorDiagnosticSnapshot()
        guard snapshot.windowAttached, snapshot.windowIsKey,
              Self.keyboardNotificationMatchesActiveScreen(
                  sourceScreenIdentifier: sourceScreenIdentifier,
                  activeScreenIdentifier: snapshot.screenIdentifier
              ) else { return }
        updateKeyboardAnimation(duration: animationDuration, curve: animationCurve)
        if activeInputMode == .direct, snapshot.isSoftwareKeyboardSuppressed {
            setSoftwareKeyboardPresentation(.hidden, terminal: terminal)
            return
        }
        let presentation = Self.softwareKeyboardPresentation(
            for: frame,
            in: snapshot.screenFrame,
            minimumHeight: softwareKeyboardMinimumHeight
        )
        if !presentation.isVisible {
            handleLocalSoftwareKeyboardHidden(
                sourceScreenIdentifier: sourceScreenIdentifier,
                animationDuration: animationDuration,
                animationCurve: animationCurve
            )
        } else {
            let composerOwnsInput = activeInputMode == .chat && activeComposerInput?.isComposerFirstResponder == true
            guard composerOwnsInput || (Self.desiredKeyboardVisible(inputs: currentInputs)
                && snapshot.isSoftwareInputActive && !snapshot.isSoftwareKeyboardSuppressed) else { return }
            hardwareKeyboardAttachedWhenShown = snapshot.hasHardwareKeyboardAttached
            setSoftwareKeyboardPresentation(presentation, terminal: terminal)
        }
    }

    func noteSoftwareKeyboardHidden(
        isLocal: Bool?,
        sourceScreenIdentifier: ObjectIdentifier?,
        animationDuration: TimeInterval?,
        animationCurve: TerminalKeyboardAnimationCurve?
    ) {
        guard isLocal != false else {
            noteExternalKeyboardOwnership()
            return
        }
        #if DEBUG
        guard !Self.usesUITestKeyboardFrameSimulation else { return }
        #endif
        handleLocalSoftwareKeyboardHidden(
            sourceScreenIdentifier: sourceScreenIdentifier,
            animationDuration: animationDuration,
            animationCurve: animationCurve
        )
    }

    func handleLocalSoftwareKeyboardHidden(
        sourceScreenIdentifier: ObjectIdentifier?,
        animationDuration: TimeInterval?,
        animationCurve: TerminalKeyboardAnimationCurve?
    ) {
        guard activeTerminalSceneIsForeground,
              inputOwnership.allowsLocalAcquisition else { return }
        updateKeyboardAnimation(duration: animationDuration, curve: animationCurve)
        if let terminal = activeTerminal {
            let snapshot = terminal.keyboardCoordinatorDiagnosticSnapshot()
            guard Self.keyboardNotificationMatchesActiveScreen(
                sourceScreenIdentifier: sourceScreenIdentifier,
                activeScreenIdentifier: snapshot.screenIdentifier
            ) else {
                return
            }
            if activeInputMode == .direct, snapshot.isSoftwareKeyboardSuppressed {
                setSoftwareKeyboardPresentation(.hidden, terminal: terminal)
                return
            }
        }
        // A frame change can precede will-hide and did-hide. Keep the first
        // verification so duplicate notifications do not erase visible history.
        let wasVisible = isSoftwareKeyboardVisible
        let hardwareKeyboardWasAttached = hardwareKeyboardAttachedWhenShown
        if !wasVisible, presentationVerifyTask != nil { return }
        clearSoftwareKeyboardObservation()
        guard let paneId = activePaneId,
              let terminal = activeTerminal else { return }
        let snapshot = terminal.keyboardCoordinatorDiagnosticSnapshot()
        guard Self.desiredPaneInputActive(inputs: currentInputs), !isUserHidden,
              snapshot.windowAttached, snapshot.windowIsKey else { return }
        switch activeInputMode {
        case .direct:
            guard snapshot.isSoftwareInputActive, !snapshot.isSoftwareKeyboardSuppressed else { return }
        case .chat:
            guard activeComposerInput?.allowsComposerFocus == true, hardwareKeyboardWasAttached != nil else { return }
        }
        schedulePresentationVerify(
            for: paneId,
            terminal: terminal,
            layoutSource: hardwareKeyboardWasAttached.map {
                .observedDismissal(hardwareKeyboardWasAttached: $0)
            } ?? .observedEventsOnly
        )
    }

    func noteExternalKeyboardOwnership() {
        inputOwnership = .external(generation: UUID())
        cancelPresentationVerify()
        pendingPresentationRequest = .none
        explicitPresentationRecovery = nil
        clearSoftwareKeyboardObservation()
        releaseTerminalInputIfOwned()
        markDirty(reason: "externalInputOwnership")
    }

    func clearSoftwareKeyboardObservation() {
        setSoftwareKeyboardPresentation(.hidden)
    }

    func detachAccessoryAndClearSoftwareKeyboardObservation() {
        activeTerminal?.setTerminalInputAccessorySuppressed(true)
        clearSoftwareKeyboardObservation()
    }

    func suppressAccessory(
        for terminal: any TerminalKeyboardInputSession
    ) {
        terminal.setTerminalInputAccessorySuppressed(true)
    }

    private func updateKeyboardAnimation(
        duration: TimeInterval?,
        curve: TerminalKeyboardAnimationCurve?
    ) {
        if let duration, duration > 0, keyboardAnimationDuration != duration {
            keyboardAnimationDuration = duration
        }
        if let curve, keyboardAnimationCurve != curve {
            keyboardAnimationCurve = curve
        }
    }

    func setSoftwareKeyboardPresentation(
        _ presentation: SoftwareKeyboardPresentation,
        terminal: (any TerminalKeyboardInputSession)? = nil
    ) {
        let terminal = terminal ?? activeTerminal
        if !presentation.isVisible {
            hardwareKeyboardAttachedWhenShown = nil
        }
        if presentation.isVisible {
            cancelPresentationVerify()
            presentationRefreshAttemptCount = 0
            terminal?.setTerminalInputAccessorySuppressed(false)
        }
        guard softwareKeyboardPresentation != presentation else { return }
        softwareKeyboardPresentation = presentation
        markDirty(reason: presentation.isVisible ? "keyboardShown" : "keyboardHidden")
    }

    func reconcileSoftwareKeyboardPresentation(
        terminal: any TerminalKeyboardInputSession,
        snapshot: TerminalKeyboardCoordinatorDiagnosticSnapshot
    ) {
        // Native composer notifications own its geometry; Ghostty is not its responder.
        guard activeInputMode == .direct else { return }
        #if DEBUG
        guard !Self.usesUITestKeyboardFrameSimulation else { return }
        #endif
        guard presentationVerifyTask == nil else { return }
        if snapshot.isSoftwareKeyboardSuppressed {
            setSoftwareKeyboardPresentation(.hidden, terminal: terminal)
            return
        }
        // The guide belongs to the terminal that keyboard avoidance moves and
        // resizes. Do not feed that derived geometry back into a visible frame;
        // native notifications own changes after presentation is established.
        guard !isSoftwareKeyboardVisible else { return }
        guard activeTerminalSceneIsForeground,
              Self.desiredKeyboardVisible(inputs: currentInputs),
              snapshot.windowAttached,
              snapshot.windowIsKey,
              snapshot.isSoftwareInputActive else {
            return
        }
        let presentation = Self.softwareKeyboardPresentation(
            for: snapshot.keyboardLayoutFrame,
            in: snapshot.screenFrame,
            minimumHeight: softwareKeyboardMinimumHeight
        )
        guard presentation.isVisible else { return }
        setSoftwareKeyboardPresentation(presentation, terminal: terminal)
    }

    var activeTerminal: (any TerminalKeyboardInputSession)? {
        activePaneId.flatMap { terminalProvider?($0) }
    }

    func makeLocalInputOwnershipAvailable() {
        inputOwnership = .available(generation: UUID())
    }

    func invalidateInputOwnershipGeneration() {
        if inputOwnership.allowsLocalAcquisition {
            makeLocalInputOwnershipAvailable()
        } else {
            inputOwnership = .external(generation: UUID())
        }
    }

    private func releaseTerminalInputIfOwned() {
        releaseComposerInputs()
        guard let terminal = activeTerminal else { return }
        let snapshot = terminal.keyboardCoordinatorDiagnosticSnapshot()
        guard snapshot.isFirstResponder || snapshot.isSoftwareInputActive else { return }
        terminal.releaseTerminalInput()
    }

    func recordLocalInputOwnershipIfNeeded(
        snapshot: TerminalKeyboardCoordinatorDiagnosticSnapshot
    ) {
        guard activeTerminalSceneIsForeground,
              inputOwnership.allowsLocalAcquisition,
              snapshot.isFirstResponder || snapshot.isSoftwareInputActive else {
            return
        }
        let localOwnership = InputOwnership.local(generation: inputOwnership.generation)
        if inputOwnership != localOwnership {
            inputOwnership = localOwnership
        }
    }

    func requestAutomaticPresentationRefresh() {
        guard explicitPresentationRecovery == nil,
              pendingPresentationRequest == .none else {
            return
        }
        pendingPresentationRequest = .automaticRefresh
    }

    var currentInputs: StateInputs {
        let paneId = activePaneId
        return StateInputs(
            viewActive: viewActive,
            activePaneInputEligible: paneId.flatMap { paneInputEligibleById[$0] } ?? false,
            activePaneWindowAttached: paneId.flatMap { paneWindowAttachedById[$0] } ?? false,
            allowsLocalInputOwnership: activeTerminalSceneIsForeground
                && inputOwnership.allowsLocalAcquisition,
            userHidKeyboard: isUserHidden,
            findNavigatorActive: findNavigatorState.isActive,
            inputMode: paneId.flatMap { inputModeProvider?($0) } ?? .direct
        )
    }
}
#endif
