//
//  GhosttyTerminalHardwarePressRouting+iOS.swift
//  VVTerm
//
//  iOS hardware press routing into terminal and system text input.
//

#if os(iOS)
import UIKit

extension GhosttyTerminalView {
    private func shouldRedirectNativeSelectionPressesToTerminalInput(_ presses: Set<UIPress>) -> Bool {
        guard isNativeSelectionTextInputContext else { return false }
        return presses.contains { press in
            guard let key = press.key else { return false }
            return !key.modifierFlags.contains(.command)
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if shouldRedirectNativeSelectionPressesToTerminalInput(presses) {
            guard exitNativeSelectionTextInputContextForTerminalInput() else {
                super.pressesBegan(presses, with: event)
                return
            }
            imeProxyTextView.pressesBegan(presses, with: event)
            return
        }

        let pendingCount = pendingSystemTextInputHardwareKeys.count
        let result = processHardwarePressesBegan(presses, event: event)
        if !result.forwardedToSystem.isEmpty {
            super.pressesBegan(result.forwardedToSystem, with: event)
            removeUnconsumedPendingSystemTextInputHardwareKeys(after: pendingCount)
        }

        if result.didHandleGhosttyInput {
            requestRender()
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let result = processHardwarePressesEnded(presses, event: event)
        if !result.forwardedToSystem.isEmpty {
            super.pressesEnded(result.forwardedToSystem, with: event)
        }

        if result.didHandleGhosttyInput {
            requestRender()
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        super.pressesCancelled(presses, with: event)
        processHardwarePressesCancelled(presses)
    }

    func isRepeatableSpecialHardwareKey(_ key: UIKey) -> Bool {
        switch key.keyCode {
        case .keyboardDeleteOrBackspace,
             .keyboardDeleteForward,
             .keyboardUpArrow,
             .keyboardDownArrow,
             .keyboardLeftArrow,
             .keyboardRightArrow,
             .keyboardHome,
             .keyboardEnd,
             .keyboardPageUp,
             .keyboardPageDown:
            return true
        default:
            return false
        }
    }

    private func isPrintableHardwareKeyEvent(_ event: Ghostty.Input.KeyEvent) -> Bool {
        event.unshiftedCodepoint >= 0x20 || !(event.text?.isEmpty ?? true)
    }

    func fallbackHardwareKey(for key: UIKey) -> Ghostty.Input.Key? {
        switch key.keyCode {
        case .keyboardLeftShift:
            return .shiftLeft
        case .keyboardRightShift:
            return .shiftRight
        case .keyboardCapsLock:
            return .capsLock
        case .keyboardReturnOrEnter:
            return .enter
        case .keyboardDeleteOrBackspace:
            return .backspace
        case .keyboardDeleteForward:
            return .delete
        case .keyboardTab:
            return .tab
        case .keyboardEscape:
            return .escape
        case .keyboardUpArrow:
            return .arrowUp
        case .keyboardDownArrow:
            return .arrowDown
        case .keyboardLeftArrow:
            return .arrowLeft
        case .keyboardRightArrow:
            return .arrowRight
        case .keyboardHome:
            return .home
        case .keyboardEnd:
            return .end
        case .keyboardPageUp:
            return .pageUp
        case .keyboardPageDown:
            return .pageDown
        default:
            break
        }

        let candidates = [key.charactersIgnoringModifiers, key.characters]
        for candidate in candidates where !candidate.isEmpty {
            switch candidate {
            case "UIKeyInputEscape":
                return .escape
            case "UIKeyInputUpArrow":
                return .arrowUp
            case "UIKeyInputDownArrow":
                return .arrowDown
            case "UIKeyInputLeftArrow":
                return .arrowLeft
            case "UIKeyInputRightArrow":
                return .arrowRight
            case "UIKeyInputHome":
                return .home
            case "UIKeyInputEnd":
                return .end
            case "UIKeyInputPageUp":
                return .pageUp
            case "UIKeyInputPageDown":
                return .pageDown
            case UIKeyCommand.inputEscape:
                return .escape
            case UIKeyCommand.inputUpArrow:
                return .arrowUp
            case UIKeyCommand.inputDownArrow:
                return .arrowDown
            case UIKeyCommand.inputLeftArrow:
                return .arrowLeft
            case UIKeyCommand.inputRightArrow:
                return .arrowRight
            case UIKeyCommand.inputHome:
                return .home
            case UIKeyCommand.inputEnd:
                return .end
            case UIKeyCommand.inputPageUp:
                return .pageUp
            case UIKeyCommand.inputPageDown:
                return .pageDown
            default:
                continue
            }
        }

        return nil
    }

    @discardableResult
    func registerHardwareKeyRepeat(
        keyCode: UInt16,
        source: TerminalHardwareKeyRepeatSource,
        event: Ghostty.Input.KeyEvent,
        isRepeatableSpecialKey: Bool,
        modifiers: UIKeyModifierFlags,
        hasActiveIMEComposition: Bool
    ) -> TerminalHardwareKeyRepeatState<Ghostty.Input.KeyEvent>.Registration? {
        guard TerminalHardwareKeyRepeatPolicy.shouldRepeat(
            source: source,
            isPrintableKey: isPrintableHardwareKeyEvent(event),
            isRepeatableSpecialKey: isRepeatableSpecialKey,
            hasControlModifier: modifiers.contains(.control),
            hasAlternateModifier: modifiers.contains(.alternate),
            hasCommandModifier: modifiers.contains(.command),
            hasActiveIMEComposition: hasActiveIMEComposition
        ) else {
            return nil
        }

        let registration = hardwareKeyRepeatState.register(
            keyCode: keyCode,
            payload: event
        )
        if case .started(let active) = registration {
            logKeyboardLifecycle(
                "hardware.repeat.started",
                detail: "keyCode=\(keyCode) source=\(source.lifecycleDescription)"
            )
            scheduleHardwareKeyRepeatTimer(token: active.token)
        }
        return registration
    }

    private func scheduleHardwareKeyRepeatTimer(token: UUID) {
        stopHardwareKeyRepeatTimer()
        #if DEBUG
        guard !keyboardUITestUsesManualHardwareKeyRepeatClock else { return }
        #endif
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.35, repeating: 0.05)
        timer.setEventHandler { [weak self] in
            self?.handleHardwareKeyRepeatTick(token: token)
        }
        keyRepeatTimer = timer
        timer.resume()
    }

    private func stopHardwareKeyRepeatTimer() {
        keyRepeatTimer?.cancel()
        keyRepeatTimer = nil
    }

    var activeHardwareKeyRepeat: TerminalHardwareKeyRepeatState<Ghostty.Input.KeyEvent>.Active? {
        guard case .repeating(let active) = hardwareKeyRepeatState.phase else { return nil }
        return active
    }

    private var canContinueHardwareKeyRepeat: Bool {
        canRouteTerminalInput
            && hasHardwareKeyboardAttached
            && isTextInputSessionEligible
            && isTerminalTextInputActive
            && !isPaused
            && !isShuttingDown
    }

    func handleHardwareKeyRepeatTick(token: UUID) {
        guard canContinueHardwareKeyRepeat else {
            cancelTrackedHardwareInput()
            return
        }
        guard let active = hardwareKeyRepeatState.active(for: token), let surface else { return }
        surface.sendKeyEvent(hardwareKeyEvent(active.payload, action: .repeat))
        requestRender()
    }

    @discardableResult
    func endHardwareKeyRepeat(keyCode: UInt16) -> TerminalHardwareKeyRepeatState<Ghostty.Input.KeyEvent>.Active? {
        guard let active = hardwareKeyRepeatState.end(keyCode: keyCode) else { return nil }
        stopHardwareKeyRepeatTimer()
        logKeyboardLifecycle("hardware.repeat.ended", detail: "keyCode=\(keyCode)")
        return active
    }

    func cancelTrackedHardwareInput() {
        stopHardwareKeyRepeatTimer()
        let active = hardwareKeyRepeatState.cancel()
        if let active {
            logKeyboardLifecycle("hardware.repeat.cancelled", detail: "keyCode=\(active.keyCode)")
        }
        var trackedPresses = hardwarePressesSentToGhostty
        hardwarePressesSentToGhostty.removeAll()
        systemTextInputPresses.removeAll()
        terminalAltOptionKeyCodes.removeAll()
        pendingSystemTextInputHardwareKeys.removeAll()

        guard let surface else { return }
        var didSendRelease = false
        if let active {
            trackedPresses.removeValue(forKey: active.keyCode)
            surface.sendKeyEvent(hardwareKeyEvent(active.payload, action: .release))
            didSendRelease = true
        }
        for event in trackedPresses.values {
            surface.sendKeyEvent(hardwareKeyEvent(event, action: .release))
            didSendRelease = true
        }
        if didSendRelease {
            requestRender()
        }
    }

    func hardwareKeyEvent(
        _ event: Ghostty.Input.KeyEvent,
        action: Ghostty.Input.Action,
        text: String? = nil
    ) -> Ghostty.Input.KeyEvent {
        Ghostty.Input.KeyEvent(
            key: event.key,
            action: action,
            text: text ?? event.text,
            composing: false,
            mods: event.mods,
            consumedMods: event.consumedMods,
            unshiftedCodepoint: event.unshiftedCodepoint
        )
    }
}
#endif
