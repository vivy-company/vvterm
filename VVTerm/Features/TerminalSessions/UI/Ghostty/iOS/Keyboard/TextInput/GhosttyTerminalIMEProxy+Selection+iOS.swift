#if os(iOS)
import OSLog
import UIKit

extension TerminalIMEProxyTextView {
    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        guard let position = position as? TerminalNativeTextPosition, isCurrent(position) else { return nil }
        switch direction {
        case .left, .up:
            return makeTextRange(
                start: activeClampedOffset(position.offset, adding: -1),
                end: activeClampedOffset(position.offset)
            )
        case .right, .down:
            return makeTextRange(
                start: activeClampedOffset(position.offset),
                end: activeClampedOffset(position.offset, adding: 1)
            )
        @unknown default:
            return makeTextRange(
                start: activeClampedOffset(position.offset),
                end: activeClampedOffset(position.offset, adding: 1)
            )
        }
    }

    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection {
        .natural
    }

    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {
    }

    func firstRect(for range: UITextRange) -> CGRect {
        if documentMode == .nativeSelection {
            guard let terminalOwner,
                  let range = terminalOwner.nativeSelectionSnapshot.nativeRange(from: range) else {
                return .zero
            }
            return terminalOwner.nativeSelectionSnapshot.firstRect(for: range)
        }
        return terminalOwner?.imeProxyFirstRect(for: range) ?? .zero
    }

    func caretRect(for position: UITextPosition) -> CGRect {
        if documentMode == .nativeSelection {
            guard let terminalOwner,
                  let position = position as? TerminalNativeTextPosition, isCurrent(position) else {
                return .zero
            }
            return terminalOwner.nativeSelectionSnapshot.caretRect(for: position.offset)
        }
        return terminalOwner?.imeProxyCaretRect(for: position) ?? .zero
    }

    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        guard documentMode == .nativeSelection,
              let terminalOwner,
              let range = terminalOwner.nativeSelectionSnapshot.nativeRange(from: range) else {
            return []
        }
        return terminalOwner.nativeSelectionSnapshot.selectionRects(for: range)
    }

    func closestPosition(to point: CGPoint) -> UITextPosition? {
        if documentMode == .nativeSelection, let terminalOwner {
            return makeTextPosition(
                offset: terminalOwner.nativeSelectionSnapshot.offset(for: point)
            )
        }
        return makeTextPosition(offset: textInputDocumentLength)
    }

    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
        if documentMode == .nativeSelection {
            guard let terminalOwner,
                  let range = terminalOwner.nativeSelectionSnapshot.nativeRange(from: range) else {
                return nil
            }
            let offset = terminalOwner.nativeSelectionSnapshot.offset(for: point)
            let upperBound = terminalOwner.nativeSelectionSnapshot.upperBound(of: range)
            return makeTextPosition(
                offset: min(max(offset, range.location), upperBound)
            )
        }
        guard let range = range as? TerminalNativeTextRange, isCurrent(range) else {
            return closestPosition(to: point)
        }
        return makeTextPosition(offset: range.endPosition.offset)
    }

    func characterRange(at point: CGPoint) -> UITextRange? {
        guard documentMode == .nativeSelection,
              let terminalOwner,
              let range = terminalOwner.nativeSelectionSnapshot.characterRange(at: point) else {
            return nil
        }
        let upperBound = terminalOwner.nativeSelectionSnapshot.upperBound(of: range)
        return makeTextRange(start: range.location, end: upperBound)
    }

    func textStyling(at position: UITextPosition, in direction: UITextStorageDirection) -> [NSAttributedString.Key: Any]? {
        markedTextStyle
    }

    @available(iOS 16.0, *)
    func editMenu(for textRange: UITextRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard documentMode == .nativeSelection, let terminalOwner else { return nil }
        return UIMenu(children: terminalOwner.nativeSelectionMenuElements())
    }

    func position(within range: UITextRange, atCharacterOffset offset: Int) -> UITextPosition? {
        guard let range = range as? TerminalNativeTextRange, isCurrent(range) else { return nil }
        return makeTextPosition(
            offset: activeClampedOffset(range.startPosition.offset, adding: offset)
        )
    }

    func characterOffset(of position: UITextPosition, within range: UITextRange) -> Int {
        guard let position = position as? TerminalNativeTextPosition,
              let range = range as? TerminalNativeTextRange, isCurrent(range), isCurrent(position) else {
            return 0
        }
        return activeClampedOffset(position.offset)
            - activeClampedOffset(range.startPosition.offset)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let terminalOwner else {
            super.pressesBegan(presses, with: event)
            return
        }
        let pendingCount = terminalOwner.pendingSystemTextInputHardwareKeys.count
        let result = terminalOwner.processHardwarePressesBegan(presses, event: event)
        if !result.forwardedToSystem.isEmpty {
            super.pressesBegan(result.forwardedToSystem, with: event)
            terminalOwner.removeUnconsumedPendingSystemTextInputHardwareKeys(after: pendingCount)
        }
        if result.didHandleGhosttyInput {
            terminalOwner.requestRender()
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let terminalOwner else {
            super.pressesEnded(presses, with: event)
            return
        }
        let result = terminalOwner.processHardwarePressesEnded(presses, event: event)
        if !result.forwardedToSystem.isEmpty {
            super.pressesEnded(result.forwardedToSystem, with: event)
        }
        if result.didHandleGhosttyInput {
            terminalOwner.requestRender()
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        super.pressesCancelled(presses, with: event)
        terminalOwner?.processHardwarePressesCancelled(presses)
    }

    func moveSelectionLeft() {
        guard selectedRange.location > 0 else { return }
        let previousRange = (documentBuffer as NSString).rangeOfComposedCharacterSequence(at: selectedRange.location - 1)
        selectedRange = NSRange(location: previousRange.location, length: 0)
        notifyTextInputStateDidChange()
    }

    func moveSelectionRight() {
        let length = documentBuffer.utf16.count
        guard selectedRange.location < length else { return }
        let nextRange = (documentBuffer as NSString).rangeOfComposedCharacterSequence(at: selectedRange.location)
        selectedRange = NSRange(location: nextRange.location + nextRange.length, length: 0)
        notifyTextInputStateDidChange()
    }

    func moveSelectionToStart() {
        selectedRange = NSRange(location: 0, length: 0)
        notifyTextInputStateDidChange()
    }

    func moveSelectionToEnd() {
        selectedRange = NSRange(location: documentBuffer.utf16.count, length: 0)
        notifyTextInputStateDidChange()
    }

    @objc
    func handleTerminalNavigationCommand(_ sender: UIKeyCommand) {
        terminalOwner?.handleIMEProxyNavigationCommand(sender)
    }

    func notifyTextInputStateDidChange() {
        terminalOwner?.syncTextInputModelFromIMEProxy()
    }

    func prepareTerminalInputDocument() -> Bool {
        guard documentMode == .nativeSelection else { return true }
        guard terminalOwner?.suppressIMEProxyCallbacks != true else { return true }
        return terminalOwner?.exitNativeSelectionTextInputContextForTerminalInput() == true
    }

    var usesDeleteRepeatAnchor: Bool {
        documentBuffer.isEmpty && terminalOwner?.canRouteProxyDeleteBackward == true
    }

    private var deleteRepeatAnchorText: String {
        deleteRepeatAnchorUsesAlternate ? "\u{2060}" : "\u{200B}"
    }

    var textInputDocument: String {
        usesDeleteRepeatAnchor ? deleteRepeatAnchorText : documentBuffer
    }

    private var textInputDocumentLength: Int {
        (textInputDocument as NSString).length
    }

    var activeDocumentLength: Int {
        if documentMode == .nativeSelection {
            return terminalOwner?.nativeSelectionSnapshot.length ?? 0
        }
        return textInputDocumentLength
    }

    var activeDocumentColumns: Int {
        if documentMode == .nativeSelection {
            return terminalOwner?.nativeSelectionSnapshot.columns ?? 1
        }
        return 1
    }

    var effectiveTextInputSelectedRange: NSRange {
        usesDeleteRepeatAnchor ? NSRange(location: textInputDocumentLength, length: 0) : selectedRange
    }

    func notifyVirtualDeleteAnchorDidChange() {
        inputDelegate?.textWillChange(self)
        deleteRepeatAnchorUsesAlternate.toggle()
        inputDelegate?.textDidChange(self)
    }

    func clampedRange(_ range: NSRange) -> NSRange {
        let length = documentBuffer.utf16.count
        let location = min(max(range.location, 0), length)
        let rangeLength = min(max(range.length, 0), max(length - location, 0))
        return NSRange(location: location, length: rangeLength)
    }

    func clampedTextInputRange(_ range: NSRange) -> NSRange {
        let length = textInputDocumentLength
        let location = min(max(range.location, 0), length)
        let rangeLength = min(max(range.length, 0), max(length - location, 0))
        return NSRange(location: location, length: rangeLength)
    }

    private func clampedOffset(_ offset: Int) -> Int {
        min(max(offset, 0), textInputDocumentLength)
    }

    func activeClampedOffset(_ offset: Int) -> Int {
        min(max(offset, 0), activeDocumentLength)
    }

    func activeClampedOffset(_ offset: Int, adding delta: Int) -> Int {
        let addition = activeClampedOffset(offset).addingReportingOverflow(delta)
        if addition.overflow {
            return delta >= 0 ? activeDocumentLength : 0
        }
        return activeClampedOffset(addition.partialValue)
    }

    func activeClampedOffset(_ offset: Int, subtracting delta: Int) -> Int {
        let subtraction = activeClampedOffset(offset).subtractingReportingOverflow(delta)
        if subtraction.overflow {
            return delta >= 0 ? 0 : activeDocumentLength
        }
        return activeClampedOffset(subtraction.partialValue)
    }

    func saturatingProduct(_ value: Int, _ factor: Int) -> Int {
        let multiplication = value.multipliedReportingOverflow(by: factor)
        guard multiplication.overflow else { return multiplication.partialValue }
        return (value >= 0) == (factor >= 0) ? Int.max : Int.min
    }

    static func makeTerminalNavigationCommands(action: Selector) -> [UIKeyCommand] {
        terminalNavigationInputs.flatMap { input in
            terminalNavigationModifierCombinations.compactMap { modifiers in
                guard TerminalSplitShortcutRouting.command(
                    for: input,
                    modifiers: modifiers.terminalSplitShortcutModifiers
                ) == nil else {
                    return nil
                }
                let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
                if #available(iOS 15.0, *) {
                    command.wantsPriorityOverSystemBehavior = true
                    command.allowsAutomaticLocalization = false
                    command.allowsAutomaticMirroring = false
                }
                return command
            }
        }
    }
}

#endif
