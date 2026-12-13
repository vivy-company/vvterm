#if os(iOS)
import UIKit

extension GhosttyTerminalView {
    private func fallbackHardwareEvent(
        key: Ghostty.Input.Key,
        action: Ghostty.Input.Action,
        modifiers: UIKeyModifierFlags
    ) -> Ghostty.Input.KeyEvent {
        let mods = Ghostty.Input.Mods(uiKeyModifiers: modifiers)
        let consumedMods = Ghostty.Input.Mods(
            uiKeyModifiers: modifiers.subtracting([.control, .command])
        )
        return .init(
            key: key,
            action: action,
            text: nil,
            composing: false,
            mods: mods,
            consumedMods: consumedMods,
            unshiftedCodepoint: 0
        )
    }

    private func sendDirectHardwareKeyEvent(
        _ key: UIKey,
        action: ghostty_input_action_e,
        surface cSurface: ghostty_surface_t
    ) -> Ghostty.Input.KeyEvent? {
        let ghosttyAction: Ghostty.Input.Action = switch action {
        case GHOSTTY_ACTION_PRESS: .press
        case GHOSTTY_ACTION_RELEASE: .release
        case GHOSTTY_ACTION_REPEAT: .repeat
        default: .press
        }
        guard let event = Ghostty.Input.KeyEvent(uiKey: key, action: ghosttyAction) else {
            return nil
        }
        guard event.withCValue(execute: { cEvent in
            ghostty_surface_key(cSurface, cEvent)
        }) else { return nil }
        return event
    }

    private func isTextInputModifierOnlyKey(_ key: UIKey) -> Bool {
        switch key.keyCode {
        case .keyboardLeftShift,
             .keyboardRightShift,
             .keyboardLeftAlt,
             .keyboardRightAlt:
            return key.characters.isEmpty && key.charactersIgnoringModifiers.isEmpty
        default:
            return false
        }
    }

    private func optionKeySide(for key: UIKey) -> TerminalOptionKeySide? {
        switch key.keyCode {
        case .keyboardLeftAlt: .left
        case .keyboardRightAlt: .right
        default: nil
        }
    }

    private func shouldUseOptionKeyAsTerminalAlt(_ key: UIKey) -> Bool {
        guard let side = optionKeySide(for: key) else { return false }
        return TerminalDefaults.optionAsAltMode().usesOptionKeyAsAlt(side)
    }

    private func usesActiveOptionKeyAsTerminalAlt(for key: UIKey) -> Bool {
        guard key.modifierFlags.contains(.alternate) else { return false }
        if optionKeySide(for: key) != nil {
            return shouldUseOptionKeyAsTerminalAlt(key)
        }
        return !terminalAltOptionKeyCodes.isEmpty
    }

    @discardableResult
    private func sendHardwarePressToGhostty(
        _ key: UIKey,
        keyCode: UInt16,
        surface: Ghostty.Surface,
        cSurface: ghostty_surface_t
    ) -> Bool {
        if let event = sendDirectHardwareKeyEvent(
            key,
            action: GHOSTTY_ACTION_PRESS,
            surface: cSurface
        ) {
            hardwarePressesSentToGhostty[keyCode] = event
            registerHardwareKeyRepeat(
                keyCode: keyCode,
                source: .directTerminal,
                event: event,
                isRepeatableSpecialKey: isRepeatableSpecialHardwareKey(key),
                modifiers: key.modifierFlags,
                hasActiveIMEComposition: textInputModel.hasActiveIMEComposition
            )
            return true
        }

        guard let fallbackKey = fallbackHardwareKey(for: key) else {
            return false
        }

        let event = fallbackHardwareEvent(
            key: fallbackKey,
            action: .press,
            modifiers: key.modifierFlags
        )
        surface.sendKeyEvent(event)
        hardwarePressesSentToGhostty[keyCode] = event
        registerHardwareKeyRepeat(
            keyCode: keyCode,
            source: .directTerminal,
            event: event,
            isRepeatableSpecialKey: isRepeatableSpecialHardwareKey(key),
            modifiers: key.modifierFlags,
            hasActiveIMEComposition: textInputModel.hasActiveIMEComposition
        )
        return true
    }

    private func shouldRoutePressToSystemTextInput(_ key: UIKey) -> Bool {
        let keyProducesText = !(key.characters.isEmpty && key.charactersIgnoringModifiers.isEmpty)
        if key.keyCode == .keyboardDeleteOrBackspace,
           TerminalHardwareTextInputRoutingPolicy.shouldRouteBackwardDeleteToSystemTextInput(
               inputModeAllowsOneToOneText: TerminalHardwareTextInputRoutingPolicy
                   .inputModeAllowsOneToOneHardwareText(
                       imeProxyTextView.textInputMode?.primaryLanguage
                   ),
               hasLocalTextInputSession: hasLocalTextInputSession,
               hasControlModifier: key.modifierFlags.contains(.control),
               hasAlternateModifier: key.modifierFlags.contains(.alternate),
               hasCommandModifier: key.modifierFlags.contains(.command)
           ) {
            return true
        }
        return TerminalHardwareTextInputRoutingPolicy.shouldRoutePressToSystemTextInput(
            hasControlModifier: key.modifierFlags.contains(.control),
            hasAlternateModifier: key.modifierFlags.contains(.alternate),
            usesAlternateModifierAsTerminalAlt: usesActiveOptionKeyAsTerminalAlt(for: key),
            hasCommandModifier: key.modifierFlags.contains(.command),
            hasActiveIMEComposition: textInputModel.hasActiveIMEComposition,
            isSystemTextInputToggleKey: key.keyCode == .keyboardCapsLock,
            isTextInputModifierOnlyKey: isTextInputModifierOnlyKey(key),
            hasTerminalFallbackKey: fallbackHardwareKey(for: key) != nil,
            keyProducesText: keyProducesText
        )
    }

    private func directlyRoutableHardwareText(for key: UIKey) -> String? {
        TerminalHardwareTextInputRoutingPolicy.directlyRoutableText(
            key.characters,
            primaryLanguage: imeProxyTextView.textInputMode?.primaryLanguage,
            hasControlModifier: key.modifierFlags.contains(.control),
            hasAlternateModifier: key.modifierFlags.contains(.alternate),
            hasCommandModifier: key.modifierFlags.contains(.command),
            hasActiveIMEComposition: textInputModel.hasActiveIMEComposition
        )
    }

    func processHardwarePressesBegan(_ presses: Set<UIPress>, event _: UIPressesEvent?) -> HardwarePressResult {
        guard let surface = surface, let cSurface = surface.unsafeCValue else {
            return HardwarePressResult(forwardedToSystem: presses, didHandleGhosttyInput: false)
        }
        guard canRouteTerminalInput else {
            return HardwarePressResult(forwardedToSystem: presses, didHandleGhosttyInput: false)
        }

        var result = HardwarePressResult()
        for press in presses {
            guard let key = press.key else {
                result.forwardedToSystem.insert(press)
                continue
            }
            markHardwareKeyboardDetectedFromKeyPress()
            if handlePasteShortcut(key) {
                result.didHandleGhosttyInput = true
                continue
            }
            if handleCommandShortcut(key) { continue }
            if key.modifierFlags.contains(.command) {
                result.forwardedToSystem.insert(press)
                continue
            }
            if isNativeSelectionTextInputContext {
                clearNativeSelectionStateForTerminalInput()
            }
            if textInputModel.hasActiveIMEComposition, key.keyCode == .keyboardEscape {
                invalidateLocalTextInputSession()
                result.didHandleGhosttyInput = true
                continue
            }
            let keyCode = UInt16(key.keyCode.rawValue)
            if shouldUseOptionKeyAsTerminalAlt(key) {
                terminalAltOptionKeyCodes.insert(keyCode)
            }
            if let text = directlyRoutableHardwareText(for: key),
               sendInterpretedHardwareKeyText(
                   text,
                   for: key,
                   repeatSource: .layoutResolvedText
               ) {
                if hasLocalTextInputSession {
                    invalidateLocalTextInputSession()
                }
                result.didHandleGhosttyInput = true
                logKeyboardLifecycle(
                    "hardware.press.handled",
                    detail: "keyCode=\(keyCode) route=layoutResolved"
                )
                continue
            }
            if shouldRoutePressToSystemTextInput(key) {
                let keyProducesText = !(key.characters.isEmpty && key.charactersIgnoringModifiers.isEmpty)
                systemTextInputPresses.insert(keyCode)
                if TerminalHardwareTextInputRoutingPolicy.shouldMirrorSystemTextInputModifierPressToTerminal(
                    isTextInputModifierOnlyKey: isTextInputModifierOnlyKey(key)
                ) {
                    // UIKit needs Shift/Option transitions to interpret the next text key, while
                    // Ghostty still needs matching modifier press/release events.
                    if sendHardwarePressToGhostty(
                        key,
                        keyCode: keyCode,
                        surface: surface,
                        cSurface: cSurface
                    ) {
                        result.didHandleGhosttyInput = true
                    }
                    result.forwardedToSystem.insert(press)
                    continue
                }
                if TerminalHardwareTextInputRoutingPolicy.shouldRecordPendingInterpretedHardwareKey(
                    keyProducesText: keyProducesText,
                    hasControlModifier: key.modifierFlags.contains(.control),
                    hasAlternateModifier: key.modifierFlags.contains(.alternate),
                    hasCommandModifier: key.modifierFlags.contains(.command),
                    hasActiveIMEComposition: textInputModel.hasActiveIMEComposition,
                    isSystemTextInputToggleKey: key.keyCode == .keyboardCapsLock,
                    inputModeAllowsOneToOneText: TerminalHardwareTextInputRoutingPolicy
                        .inputModeAllowsOneToOneHardwareText(
                            imeProxyTextView.textInputMode?.primaryLanguage
                        )
                ) {
                    pendingSystemTextInputHardwareKeys.append(key)
                }
                result.forwardedToSystem.insert(press)
                logKeyboardLifecycle(
                    "hardware.press.forwarded",
                    detail: "keyCode=\(keyCode) route=systemText"
                )
                continue
            }

            if hasLocalTextInputSession {
                invalidateLocalTextInputSession()
            }
            if sendHardwarePressToGhostty(
                key,
                keyCode: keyCode,
                surface: surface,
                cSurface: cSurface
            ) {
                result.didHandleGhosttyInput = true
                logKeyboardLifecycle(
                    "hardware.press.handled",
                    detail: "keyCode=\(keyCode) route=terminal"
                )
            }
        }

        return result
    }

    func processHardwarePressesEnded(_ presses: Set<UIPress>, event _: UIPressesEvent?) -> HardwarePressResult {
        guard let surface else {
            return HardwarePressResult(forwardedToSystem: presses, didHandleGhosttyInput: false)
        }
        guard canRouteTerminalInput || !hardwarePressesSentToGhostty.isEmpty else {
            return HardwarePressResult(forwardedToSystem: presses, didHandleGhosttyInput: false)
        }

        var result = HardwarePressResult()
        for press in presses {
            guard let key = press.key else {
                result.forwardedToSystem.insert(press)
                continue
            }
            let keyCode = UInt16(key.keyCode.rawValue)
            let shouldForwardToSystem = systemTextInputPresses.remove(keyCode) != nil
            terminalAltOptionKeyCodes.remove(keyCode)
            guard let pressedEvent = hardwarePressesSentToGhostty.removeValue(forKey: keyCode) else {
                result.forwardedToSystem.insert(press)
                continue
            }
            endHardwareKeyRepeat(keyCode: keyCode)
            surface.sendKeyEvent(hardwareKeyEvent(pressedEvent, action: .release))
            logKeyboardLifecycle("hardware.press.ended", detail: "keyCode=\(keyCode)")
            result.didHandleGhosttyInput = true
            if shouldForwardToSystem {
                result.forwardedToSystem.insert(press)
            }
        }

        return result
    }

    func processHardwarePressesCancelled(_: Set<UIPress>) {
        logKeyboardLifecycle("hardware.press.cancelled")
        cancelTrackedHardwareInput()
    }

}

#endif
