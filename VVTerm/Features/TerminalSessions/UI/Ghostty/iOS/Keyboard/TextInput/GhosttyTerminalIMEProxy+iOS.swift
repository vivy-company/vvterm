#if os(iOS)
import OSLog
import UIKit

@MainActor
final class TerminalIMEProxyTextView: UIView, UITextInput {
    enum DocumentMode: Equatable {
        case terminalInput
        case nativeSelection
    }

    weak var terminalOwner: GhosttyTerminalView?
    /// Local mirror of recently typed input. Committed text stays in the document after
    /// being sent to the terminal (until the session is invalidated by Enter, control
    /// keys, focus changes, …) so system text services — most importantly inline
    /// dictation — can read context back and revise text through the standard
    /// UITextInput document model. Revisions are reconciled to the terminal as
    /// backspaces plus retyped text by TerminalTextInputModel.
    var documentBuffer = ""
    /// Range of `documentBuffer` holding the in-progress composition (IME preedit or an
    /// active dictation span). This portion has not been sent to the terminal yet.
    var markedRange: NSRange?
    var deleteRepeatAnchorUsesAlternate = false

    /// While a dictation session is active, inserted text is buffered like an IME
    /// composition instead of being committed to the terminal. Inline dictation (iOS 16+)
    /// keeps revising previously inserted text through the document model, which only works
    /// if that text is still present in the document. The buffer is committed when the
    /// session ends (input mode change, placeholder removal, or focus loss).
    enum DictationSessionOrigin: String {
        case inputMode
        case placeholder
    }

    var dictationSessionOrigin: DictationSessionOrigin?
    var activeDictationPlaceholder: NSObject?
    var dictationAnchorLocation = 0

    var isDictationSessionActive: Bool { dictationSessionOrigin != nil }

    // Per-keystroke IME tracing floods the console; opt in only while debugging dictation.
    static let dictationLogger: Logger = Foundation.ProcessInfo.processInfo.environment["VVTERM_DICTATION_LOG"] != nil
        ? Logger.forCategory("Dictation")
        : Logger(.disabled)

    var currentPrimaryLanguage: String {
        textInputMode?.primaryLanguage ?? "nil"
    }

    var documentMode: DocumentMode {
        terminalOwner?.isNativeSelectionTextInputContext == true
            ? .nativeSelection
            : .terminalInput
    }
    private lazy var terminalNavigationCommands: [UIKeyCommand] = Self.makeTerminalNavigationCommands(
        action: #selector(handleTerminalNavigationCommand(_:))
    )

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        clearSystemInputAssistant()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isMultipleTouchEnabled = true
        clearSystemInputAssistant()
    }

    static let terminalNavigationInputs: [String] = [
        UIKeyCommand.inputEscape,
        UIKeyCommand.inputUpArrow,
        UIKeyCommand.inputDownArrow,
        UIKeyCommand.inputLeftArrow,
        UIKeyCommand.inputRightArrow,
        UIKeyCommand.inputHome,
        UIKeyCommand.inputEnd,
        UIKeyCommand.inputPageUp,
        UIKeyCommand.inputPageDown,
    ]

    static let terminalNavigationModifierCombinations: [UIKeyModifierFlags] = {
        let supportedFlags: [UIKeyModifierFlags] = [.shift, .control, .alternate, .command]
        return (0..<(1 << supportedFlags.count)).map { mask in
            var modifiers: UIKeyModifierFlags = []
            for (index, flag) in supportedFlags.enumerated() where (mask & (1 << index)) != 0 {
                modifiers.insert(flag)
            }
            return modifiers
        }
    }()

    var text: String? {
        get { documentBuffer }
        set {
            documentBuffer = newValue?.precomposedStringWithCanonicalMapping ?? ""
            markedRange = nil
            selectedRange = NSRange(location: documentBuffer.utf16.count, length: 0)
        }
    }

    var selectedRange = NSRange(location: 0, length: 0) {
        didSet { selectedRange = clampedRange(selectedRange) }
    }

    weak var inputDelegate: UITextInputDelegate?
    var markedTextStyle: [NSAttributedString.Key: Any]?
    lazy var tokenizer: UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)

    override var canBecomeFirstResponder: Bool {
        terminalOwner?.imeProxyCanBecomeFirstResponder ?? false
    }

    override var canResignFirstResponder: Bool {
        true
    }

    override var inputAccessoryView: UIView? {
        get { terminalOwner?.resolvedInputAccessoryView() }
        set { }
    }

    override var inputView: UIView? {
        get { terminalOwner?.resolvedInputView() }
        set { }
    }

    override var textInputContextIdentifier: String? {
        terminalOwner?.currentTextInputContextIdentifier
    }

    override var keyCommands: [UIKeyCommand]? {
        terminalNavigationCommands + (super.keyCommands ?? [])
    }

    var keyboardType: UIKeyboardType {
        get { .default }
        set { }
    }

    var keyboardAppearance: UIKeyboardAppearance {
        get { terminalOwner?.resolvedKeyboardAppearance ?? .default }
        set { }
    }

    private func clearSystemInputAssistant() {
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
    }

    // Terminal output is a live remote buffer, not a document for system rewrites.
    // Keep this constant so selecting output cannot add the Writing Tools keyboard bar.
    @available(iOS 18.0, *)
    var writingToolsBehavior: UIWritingToolsBehavior {
        get { .none }
        set { }
    }

    var autocorrectionType: UITextAutocorrectionType = .no

    var autocapitalizationType: UITextAutocapitalizationType = .none

    var spellCheckingType: UITextSpellCheckingType = .no

    var smartQuotesType: UITextSmartQuotesType = .no

    var smartDashesType: UITextSmartDashesType = .no

    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no

    private var inlinePredictionRawValue: Int?

    @available(iOS 17.0, *)
    var inlinePredictionType: UITextInlinePredictionType {
        get { inlinePredictionRawValue.flatMap(UITextInlinePredictionType.init(rawValue:)) ?? .no }
        set { inlinePredictionRawValue = newValue.rawValue }
    }

    var enablesReturnKeyAutomatically: Bool {
        get { false }
        set { }
    }

    var returnKeyType: UIReturnKeyType {
        get { .default }
        set { }
    }

    override func becomeFirstResponder() -> Bool {
        terminalOwner?.logKeyboardLifecycle("imeProxy.become.begin")
        let result = super.becomeFirstResponder()
        terminalOwner?.imeProxyFocusDidChange(isFocused: result || isFirstResponder)
        terminalOwner?.logKeyboardLifecycle("imeProxy.become.end", result: result)
        return result
    }

    override func resignFirstResponder() -> Bool {
        terminalOwner?.logKeyboardLifecycle("imeProxy.resign.begin")
        let result = super.resignFirstResponder()
        terminalOwner?.imeProxyFocusDidChange(isFocused: isFirstResponder)
        terminalOwner?.logKeyboardLifecycle("imeProxy.resign.end", result: result)
        return result
    }

    var hasText: Bool {
        if documentMode == .nativeSelection {
            guard let terminalOwner else { return false }
            return terminalOwner.nativeSelectionSnapshot.length > 0
                || (terminalOwner.nativeSelectedRange?.length ?? 0) > 0
        }
        // The terminal itself can still accept Backspace when the local document is
        // empty, and UIKit uses this value to keep software-keyboard delete
        // active/repeating.
        return !documentBuffer.isEmpty || (terminalOwner?.canRouteProxyDeleteBackward ?? false)
    }
}
#endif
