//
//  GhosttyTerminalAccessoryView+iOS.swift
//  VVTerm
//
//  iOS terminal input accessory presentation.
//

#if os(iOS)
import CoreImage
import SwiftUI
import UIKit

// MARK: - Native UIKit Input Accessory View with Glass Effect

final class TerminalInputAccessoryView: UIInputView {
    private static let preferredHeight: CGFloat = 48

    weak var terminalOwner: GhosttyTerminalView?
    let onKey: (TerminalKey) -> Void
    let onCustomAction: (TerminalAccessoryCustomAction) -> Void
    private let onDismissKeyboard: () -> Void
    var inputSnapshot: TerminalAccessoryInputSnapshot
    #if DEBUG
    var voiceButtonHideCount = 0
    #endif
    var onVoice: (() -> Void)? {
        didSet {
            updateLeadingButtonsState()
        }
    }
    var onAttachment: ((TerminalComposerStore.AttachmentSource) -> Void)? {
        didSet {
            if onAttachment == nil { attachmentMenu.dismiss() }
            updateLeadingButtonsState()
        }
    }
    let attachmentMenu = TerminalAttachmentMenuPresentation()
    weak var attachmentButton: UIButton?
    var ctrlActive = false
    var altActive = false
    var commandActive = false
    var shiftActive = false
    private(set) weak var ctrlButton: UIButton?
    private(set) weak var altButton: UIButton?
    weak var commandButton: UIButton?
    private(set) weak var shiftButton: UIButton?
    weak var voiceButton: UIButton?
    weak var dismissKeyboardButton: UIButton?
    weak var leadingButtonsStack: UIStackView?
    weak var leadingButtonsSeparatorView: UIView?
    private weak var backgroundEffectView: UIVisualEffectView?
    weak var dynamicItemsStack: UIStackView?
    var scrollLeadingToLeadingButtonsConstraint: NSLayoutConstraint?
    var scrollLeadingToEdgeConstraint: NSLayoutConstraint?
    var keyRepeatTimer: DispatchSourceTimer?
    var repeatingKey: TerminalKey?

    #if DEBUG
    var diagnosticBackgroundAppearance: String {
        guard let color = backgroundEffectView?.backgroundColor else { return "missing" }
        let resolved = color.resolvedColor(with: traitCollection)
        return isDarkBackgroundColor(resolved) == true ? "dark" : "light"
    }

    var diagnosticOwnerInterfaceStyle: String {
        interfaceStyleDescription(terminalOwner?.traitCollection.userInterfaceStyle ?? .unspecified)
    }

    var diagnosticHostInterfaceStyle: String {
        interfaceStyleDescription(hostInterfaceStyle)
    }

    var diagnosticResolvedInterfaceStyle: String {
        interfaceStyleDescription(resolvedInterfaceStyle)
    }

    var diagnosticHeight: CGFloat {
        bounds.height
    }

    var diagnosticFittingHeight: CGFloat {
        systemLayoutSizeFitting(
            CGSize(width: max(bounds.width, 1), height: 0)
        ).height
    }
    #endif

    init(
        terminalOwner: GhosttyTerminalView?,
        inputSnapshot: TerminalAccessoryInputSnapshot,
        onKey: @escaping (TerminalKey) -> Void,
        onCustomAction: @escaping (TerminalAccessoryCustomAction) -> Void,
        onVoice: (() -> Void)? = nil,
        onDismissKeyboard: @escaping () -> Void
    ) {
        self.terminalOwner = terminalOwner
        self.inputSnapshot = inputSnapshot
        self.onKey = onKey
        self.onCustomAction = onCustomAction
        self.onVoice = onVoice
        self.onDismissKeyboard = onDismissKeyboard
        // The system sizes UIInputView to the active keyboard width; the
        // initial width is only a placeholder.
        super.init(
            frame: CGRect(x: 0, y: 0, width: 320, height: Self.preferredHeight),
            inputViewStyle: .keyboard
        )
        allowsSelfSizing = true
        accessibilityIdentifier = "vvterm.keyboard.accessory"
        setupView()
        observeResolvedAppearanceChanges()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.preferredHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        terminalOwner?.notifyKeyboardAvoidanceAccessoryFrameChange()
    }

    override func systemLayoutSizeFitting(_ targetSize: CGSize) -> CGSize {
        systemLayoutSizeFitting(
            targetSize,
            withHorizontalFittingPriority: .fittingSizeLevel,
            verticalFittingPriority: .fittingSizeLevel
        )
    }

    // UIKit's constraint engine measures self-sizing views through the
    // two-argument variant; the one-argument wrapper delegates here so both
    // paths report the same stable size. A divergent measurement (constraint
    // fallback vs. intrinsic size) lets the keyboard host reserve a slot
    // that disagrees with the accessory's frame, which after a floating-to-
    // docked re-attach leaves the accessory's bottom edge below the key top.
    override func systemLayoutSizeFitting(
        _ targetSize: CGSize,
        withHorizontalFittingPriority _: UILayoutPriority,
        verticalFittingPriority _: UILayoutPriority
    ) -> CGSize {
        let currentWidth = bounds.width.isFinite && bounds.width > 0
            ? bounds.width
            : 1
        let width = targetSize.width.isFinite
            && targetSize.width > 0
            && targetSize.width < UIView.layoutFittingExpandedSize.width
            ? targetSize.width
            : currentWidth
        return CGSize(width: width, height: Self.preferredHeight)
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        stopKeyRepeat()
    }

    private func setupView() {
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backgroundColor = .clear

        let blur = UIVisualEffectView(effect: nil)
        blur.translatesAutoresizingMaskIntoConstraints = false
        insertSubview(blur, at: 0)
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        backgroundEffectView = blur
        updateBackgroundEffect()

        let keyRow = TerminalAccessoryKeyRow(contentInset: 8)
        keyRow.scroll.accessibilityIdentifier = "vvterm.keyboard.accessory.keys"
        let scrollView = keyRow
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        let leadingStack = UIStackView()
        leadingStack.translatesAutoresizingMaskIntoConstraints = false
        leadingStack.axis = .horizontal
        leadingStack.spacing = 0
        leadingStack.alignment = .center
        leadingStack.distribution = .fill
        addSubview(leadingStack)
        leadingButtonsStack = leadingStack

        let voice = makeIconButton(icon: "mic.fill") { [weak self] in
            self?.onVoice?()
        }
        voice.accessibilityLabel = String(localized: "Voice input")
        voice.accessibilityIdentifier = "vvterm.keyboard.accessory.voice"
        voiceButton = voice
        leadingStack.addArrangedSubview(voice)

        let attachment = makeIconButton(icon: "paperclip") { [weak self] in
            guard let self, let button = self.attachmentButton else { return }
            self.attachmentMenu.present(from: button) { [weak self] in self?.onAttachment?($0) }
        }
        attachment.accessibilityLabel = String(localized: "Attachments")
        attachment.accessibilityIdentifier = "vvterm.keyboard.accessory.attachments"
        attachmentButton = attachment
        leadingStack.addArrangedSubview(attachment)

        let dismissKeyboard = makeIconButton(icon: "keyboard.chevron.compact.down") { [weak self] in
            self?.onDismissKeyboard()
        }
        dismissKeyboard.accessibilityLabel = String(localized: "Hide keyboard")
        dismissKeyboard.accessibilityIdentifier = "vvterm.keyboard.accessory.hide"
        dismissKeyboardButton = dismissKeyboard
        leadingStack.addArrangedSubview(dismissKeyboard)

        let leadingButtonsSeparator = makeSeparator()
        leadingButtonsSeparatorView = leadingButtonsSeparator
        addSubview(leadingButtonsSeparator)

        let leadingToButtons = scrollView.leadingAnchor.constraint(equalTo: leadingButtonsSeparator.trailingAnchor, constant: 10)
        let leadingToEdge = scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12)
        scrollLeadingToLeadingButtonsConstraint = leadingToButtons
        scrollLeadingToEdgeConstraint = leadingToEdge

        NSLayoutConstraint.activate([
            leadingStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            leadingStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            leadingButtonsSeparator.leadingAnchor.constraint(equalTo: leadingStack.trailingAnchor, constant: 10),
            leadingButtonsSeparator.centerYAnchor.constraint(equalTo: centerYAnchor),

            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            leadingToButtons,
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        let stack = keyRow.stack

        // Modifier buttons (always first, separated)
        let ctrl = makeModifierButton(title: String(localized: "Ctrl")) { [weak self] in
            self?.ctrlActive.toggle()
            self?.updateModifierState()
        }
        ctrl.accessibilityIdentifier = "vvterm.keyboard.accessory.modifier.ctrl"
        let alt = makeModifierButton(title: String(localized: "Alt")) { [weak self] in
            self?.altActive.toggle()
            self?.updateModifierState()
        }
        alt.accessibilityIdentifier = "vvterm.keyboard.accessory.modifier.alt"
        let shift = makeModifierButton(title: String(localized: "Shift")) { [weak self] in
            self?.shiftActive.toggle()
            self?.updateModifierState()
        }
        shift.accessibilityIdentifier = "vvterm.keyboard.accessory.modifier.shift"
        ctrlButton = ctrl
        altButton = alt
        shiftButton = shift
        stack.addArrangedSubview(ctrl)
        stack.addArrangedSubview(alt)
        stack.addArrangedSubview(shift)
        stack.addArrangedSubview(makeSeparator())

        let dynamicStack = UIStackView()
        dynamicStack.translatesAutoresizingMaskIntoConstraints = false
        dynamicStack.axis = .horizontal
        dynamicStack.spacing = 0
        dynamicStack.alignment = .center
        // Keep intrinsic widths for text buttons and let UIScrollView handle overflow.
        dynamicStack.setContentHuggingPriority(.required, for: .horizontal)
        dynamicStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        stack.addArrangedSubview(dynamicStack)
        dynamicItemsStack = dynamicStack

        rebuildAccessoryItems()
        updateLeadingButtonsState()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            updateBackgroundEffect()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { attachmentMenu.dismiss() }
        updateBackgroundEffect()
        terminalOwner?.notifyKeyboardAvoidanceAccessoryFrameChange()
    }

    func updateBackgroundEffect() {
        guard let backgroundEffectView else { return }
        // A standalone Settings preview inherits its card's appearance.
        guard terminalOwner != nil else {
            overrideUserInterfaceStyle = .unspecified
            backgroundColor = .clear
            backgroundEffectView.backgroundColor = .clear
            return
        }
        let interfaceStyle = resolvedInterfaceStyle
        let backgroundColor = resolveThemeBackgroundColor(for: interfaceStyle)
            .resolvedColor(with: appearanceTraits(for: interfaceStyle))
        updateInterfaceStyle(for: backgroundColor)
        self.backgroundColor = backgroundColor
        backgroundEffectView.effect = nil
        backgroundEffectView.backgroundColor = backgroundColor
    }

    func refreshAppearance() {
        updateBackgroundEffect()
        updateLeadingButtonsState()
    }

    func apply(_ snapshot: TerminalAccessoryInputSnapshot) {
        let change = snapshot.change(from: inputSnapshot)
        guard change != .none else { return }
        inputSnapshot = snapshot
        if change == .itemsAndLeadingButtons {
            rebuildAccessoryItems()
        }
        updateLeadingButtonsState()
    }

    private func updateInterfaceStyle(for backgroundColor: UIColor) {
        if #available(iOS 13.0, *) {
            let resolved = backgroundColor.resolvedColor(with: traitCollection)
            if let isDark = isDarkBackgroundColor(resolved) {
                overrideUserInterfaceStyle = isDark ? .dark : .light
            } else {
                let style = window?.traitCollection.userInterfaceStyle ?? traitCollection.userInterfaceStyle
                overrideUserInterfaceStyle = style == .unspecified ? .unspecified : style
            }
        }
    }

    private func isDarkBackgroundColor(_ color: UIColor) -> Bool? {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        if color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            return TerminalAccessoryAppearancePolicy.isDarkBackground(
                red: red,
                green: green,
                blue: blue
            )
        }

        if #available(iOS 13.0, *) {
            let ciColor = CIColor(color: color)
            return TerminalAccessoryAppearancePolicy.isDarkBackground(
                red: ciColor.red,
                green: ciColor.green,
                blue: ciColor.blue
            )
        }

        return nil
    }
}
#endif
