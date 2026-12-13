#if os(iOS)
import CoreImage
import SwiftUI
import UIKit

extension TerminalInputAccessoryView {
    func observeResolvedAppearanceChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleResolvedAppearanceChange),
            name: Ghostty.configDidReloadNotification,
            object: nil
        )
    }

    @objc private func handleResolvedAppearanceChange() {
        updateBackgroundEffect()
    }

    func rebuildAccessoryItems() {
        guard let dynamicItemsStack else { return }

        for arrangedSubview in dynamicItemsStack.arrangedSubviews {
            dynamicItemsStack.removeArrangedSubview(arrangedSubview)
            arrangedSubview.removeFromSuperview()
        }

        for item in inputSnapshot.resolvedItems {
            switch item {
            case .system(let actionID):
                guard let button = makeSystemActionButton(for: actionID) else { continue }
                dynamicItemsStack.addArrangedSubview(button)
            case .custom(let action):
                let button = makeCustomActionButton(for: action)
                dynamicItemsStack.addArrangedSubview(button)
            }
        }
    }

    private func makeSystemActionButton(for actionID: TerminalAccessorySystemActionID) -> UIButton? {
        if actionID == .commandModifier {
            let button = makeModifierButton(title: actionID.toolbarTitle) { [weak self] in
                self?.commandActive.toggle()
                self?.updateModifierState()
            }
            button.accessibilityLabel = actionID.listTitle
            button.accessibilityIdentifier = "vvterm.keyboard.accessory.system.\(actionID.rawValue)"
            commandButton = button
            updateModifierButton(button, isActive: commandActive)
            return button
        }

        guard let terminalKey = actionID.terminalKey else { return nil }

        let button: UIButton
        if let iconName = actionID.iconName {
            if actionID.isRepeatable {
                button = makeRepeatableIconButton(icon: iconName, key: terminalKey)
            } else {
                button = makeIconButton(icon: iconName) { [weak self] in
                    self?.sendKey(terminalKey)
                }
            }
        } else if actionID.isRepeatable {
            button = makeRepeatablePillButton(title: actionID.toolbarTitle, key: terminalKey)
        } else {
            button = makePillButton(title: actionID.toolbarTitle) { [weak self] in
                self?.sendKey(terminalKey)
            }
        }

        button.accessibilityLabel = actionID.listTitle
        button.accessibilityIdentifier = "vvterm.keyboard.accessory.system.\(actionID.rawValue)"
        return button
    }

    private func makeCustomActionButton(for action: TerminalAccessoryCustomAction) -> UIButton {
        let visibleTitle = String(action.title.prefix(12))
        let title = visibleTitle.isEmpty ? action.kind.title : visibleTitle
        let button = makePillButton(title: title) { [weak self] in
            self?.sendCustomAction(action)
        }
        button.accessibilityLabel = action.title
        button.accessibilityIdentifier = "vvterm.keyboard.accessory.custom.\(action.id.uuidString)"
        return button
    }

    var resolvedInterfaceStyle: UIUserInterfaceStyle {
        let ownerStyle = terminalOwner?.traitCollection.userInterfaceStyle ?? .unspecified
        let resolved = TerminalAccessoryAppearancePolicy.resolvedInterfaceStyle(
            owner: policyInterfaceStyle(ownerStyle),
            host: policyInterfaceStyle(hostInterfaceStyle)
        )
        switch resolved {
        case .unspecified:
            return .unspecified
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }

    var hostInterfaceStyle: UIUserInterfaceStyle {
        #if DEBUG
        if Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-detached-light-accessory-host"
        ) {
            return .light
        }
        #endif
        return traitCollection.userInterfaceStyle
    }

    private func policyInterfaceStyle(
        _ style: UIUserInterfaceStyle
    ) -> TerminalAccessoryAppearancePolicy.InterfaceStyle {
        switch style {
        case .light:
            return .light
        case .dark:
            return .dark
        default:
            return .unspecified
        }
    }

    #if DEBUG
    func interfaceStyleDescription(_ style: UIUserInterfaceStyle) -> String {
        switch style {
        case .light:
            return "light"
        case .dark:
            return "dark"
        default:
            return "unspecified"
        }
    }
    #endif

    func appearanceTraits(
        for interfaceStyle: UIUserInterfaceStyle
    ) -> UITraitCollection {
        guard interfaceStyle != .unspecified else { return traitCollection }
        return UITraitCollection(traitsFrom: [
            traitCollection,
            UITraitCollection(userInterfaceStyle: interfaceStyle)
        ])
    }

    func resolveThemeBackgroundColor(
        for interfaceStyle: UIUserInterfaceStyle
    ) -> UIColor {
        if let snapshot = terminalOwner?.ghosttyAppWrapper?.appearanceSnapshot {
            let appearance: TerminalColorAppearance = interfaceStyle == .dark ? .dark : .light
            let backgroundHex = snapshot.theme(for: appearance).palette.backgroundHex
            return UIColor(Color.fromHex(backgroundHex))
        }
        return UIColor { traits in
            traits.userInterfaceStyle == .dark ? .black : .systemBackground
        }
    }

    private func makePillButton(title: String, onTap: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        TerminalAccessoryButtonStyle.apply(to: button, title: title)
        button.addAction(UIAction { _ in onTap() }, for: .touchUpInside)
        return button
    }

    func makeIconButton(icon: String, onTap: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        TerminalAccessoryButtonStyle.apply(to: button, icon: icon)
        button.addAction(UIAction { _ in onTap() }, for: .touchUpInside)
        return button
    }

    private func makeRepeatablePillButton(title: String, key: TerminalKey) -> UIButton {
        makeRepeatableButton(title: title, key: key)
    }

    private func makeRepeatableIconButton(icon: String, key: TerminalKey) -> UIButton {
        makeRepeatableButton(icon: icon, key: key)
    }

    private func makeRepeatableButton(title: String = "", icon: String? = nil, key: TerminalKey) -> UIButton {
        let button = RepeatableKeyButton(type: .system)
        button.key = key
        TerminalAccessoryButtonStyle.apply(to: button, title: title, icon: icon)
        button.addTarget(self, action: #selector(repeatButtonDown(_:)), for: .touchDown)
        button.addTarget(self, action: #selector(repeatButtonUp(_:)),
                         for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        return button
    }

    func makeModifierButton(title: String, onTap: @escaping () -> Void) -> UIButton {
        makePillButton(title: title, onTap: onTap)
    }

    func makeSeparator() -> UIView {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .separator.withAlphaComponent(0.4)
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 1),
            view.heightAnchor.constraint(equalToConstant: 18)
        ])
        return view
    }

    private func sendKey(_ key: TerminalKey) {
        var modifiedKey = key
        if ctrlActive {
            modifiedKey = modifiedKey.withCtrl()
        }
        if altActive {
            modifiedKey = modifiedKey.withAlt()
        }
        if commandActive {
            modifiedKey = modifiedKey.withCommand()
        }
        if shiftActive {
            modifiedKey = modifiedKey.withShift()
        }
        if ctrlActive || altActive || commandActive || shiftActive {
            ctrlActive = false
            altActive = false
            commandActive = false
            shiftActive = false
            updateModifierState()
        }
        onKey(modifiedKey)
    }

    private func sendCustomAction(_ action: TerminalAccessoryCustomAction) {
        if ctrlActive || altActive || commandActive || shiftActive {
            ctrlActive = false
            altActive = false
            commandActive = false
            shiftActive = false
            updateModifierState()
        }
        onCustomAction(action)
    }

    @objc private func repeatButtonDown(_ sender: RepeatableKeyButton) {
        startKeyRepeat(for: sender.key)
    }

    @objc private func repeatButtonUp(_ sender: RepeatableKeyButton) {
        stopKeyRepeat()
    }

    private func startKeyRepeat(for key: TerminalKey) {
        stopKeyRepeat()
        repeatingKey = key
        sendKey(key)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.35, repeating: 0.05)
        timer.setEventHandler { [weak self] in
            guard let self = self, let repeatingKey = self.repeatingKey else { return }
            self.sendKey(repeatingKey)
        }
        keyRepeatTimer = timer
        timer.resume()
    }

    func stopKeyRepeat() {
        keyRepeatTimer?.cancel()
        keyRepeatTimer = nil
        repeatingKey = nil
    }

    func consumeModifiers() -> (ctrl: Bool, alt: Bool, command: Bool, shift: Bool) {
        let ctrl = ctrlActive
        let alt = altActive
        let command = commandActive
        let shift = shiftActive
        if ctrl || alt || command || shift {
            ctrlActive = false
            altActive = false
            commandActive = false
            shiftActive = false
            updateModifierState()
        }
        return (ctrl, alt, command, shift)
    }

    #if DEBUG
    func keyboardUITestSetModifiers(_ modifiers: TerminalAccessoryShortcutModifiers) {
        ctrlActive = modifiers.control
        altActive = modifiers.alternate
        commandActive = modifiers.command
        shiftActive = modifiers.shift
        updateModifierState()
    }
    #endif

    func updateModifierState() {
        UIView.animate(withDuration: 0.2) {
            self.updateModifierButton(self.ctrlButton, isActive: self.ctrlActive)
            self.updateModifierButton(self.altButton, isActive: self.altActive)
            self.updateModifierButton(self.commandButton, isActive: self.commandActive)
            self.updateModifierButton(self.shiftButton, isActive: self.shiftActive)
        }
    }

    private func updateModifierButton(_ button: UIButton?, isActive: Bool) {
        guard let button else { return }
        var configuration = TerminalAccessoryButtonStyle.configuration()
        configuration.attributedTitle = button.configuration?.attributedTitle
        if isActive {
            configuration.baseForegroundColor = .white
            configuration.background.backgroundColor = .systemBlue
        }
        button.configuration = configuration
        button.accessibilityTraits = isActive ? [.button, .selected] : [.button]
    }

    func updateLeadingButtonsState() {
        let voiceEnabled = onVoice != nil
        #if DEBUG
        if !voiceEnabled, voiceButton?.isHidden == false, voiceButtonHideCount < Int.max {
            voiceButtonHideCount += 1
        }
        #endif
        let dismissEnabled = inputSnapshot.showsDismissKeyboardButton
        let attachmentEnabled = inputSnapshot.showsAttachmentButton && onAttachment != nil
        if !attachmentEnabled { attachmentMenu.dismiss() }
        attachmentButton?.isHidden = !attachmentEnabled
        attachmentButton?.isEnabled = attachmentEnabled
        let hasVisibleLeadingButton = voiceEnabled || dismissEnabled || attachmentEnabled

        voiceButton?.isHidden = !voiceEnabled
        voiceButton?.isEnabled = voiceEnabled
        voiceButton?.alpha = 1.0

        dismissKeyboardButton?.isHidden = !dismissEnabled
        dismissKeyboardButton?.isEnabled = dismissEnabled
        dismissKeyboardButton?.alpha = 1.0

        leadingButtonsStack?.isHidden = !hasVisibleLeadingButton
        leadingButtonsSeparatorView?.isHidden = !hasVisibleLeadingButton
        scrollLeadingToLeadingButtonsConstraint?.isActive = hasVisibleLeadingButton
        scrollLeadingToEdgeConstraint?.isActive = !hasVisibleLeadingButton
        setNeedsLayout()
    }
}

private final class RepeatableKeyButton: UIButton {
    var key: TerminalKey = .backspace
}

#endif
