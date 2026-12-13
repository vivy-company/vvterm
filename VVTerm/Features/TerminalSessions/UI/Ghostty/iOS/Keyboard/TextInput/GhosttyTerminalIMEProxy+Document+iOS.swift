#if os(iOS)
import OSLog
import UIKit

extension TerminalIMEProxyTextView {
    private var activeDocumentID: UUID? {
        documentMode == .nativeSelection ? terminalOwner?.nativeSelectionSnapshot.documentID : nil
    }

    func isCurrent(_ position: TerminalNativeTextPosition) -> Bool {
        position.documentID == activeDocumentID
    }

    func isCurrent(_ range: TerminalNativeTextRange) -> Bool {
        isCurrent(range.startPosition) && isCurrent(range.endPosition)
    }

    func makeTextPosition(offset: Int) -> TerminalNativeTextPosition {
        TerminalNativeTextPosition(offset: offset, documentID: activeDocumentID)
    }

    func makeTextRange(start: Int, end: Int) -> TerminalNativeTextRange {
        TerminalNativeTextRange(start: start, end: end, documentID: activeDocumentID)
    }

    var selectedTextRange: UITextRange? {
        get {
            if documentMode == .nativeSelection {
                guard let terminalOwner else { return nil }
                return terminalOwner.nativeSelectionSnapshot.nativeRange(
                    terminalOwner.nativeSelectedRange
                )
            }
            let range = effectiveTextInputSelectedRange
            return makeTextRange(
                start: range.location,
                end: range.location + range.length
            )
        }
        set {
            if documentMode == .nativeSelection {
                // Display-only selection is changed by our terminal gestures, not UIKit caret updates.
                guard let terminalOwner, terminalOwner.nativeTextInteraction != nil else { return }
                if let newValue {
                    guard let range = terminalOwner.nativeSelectionSnapshot.nativeRange(from: newValue) else { return }
                    // UIKit resets its caret during layout. Only an active
                    // selection gesture can turn that reset into a user edit.
                    guard range.length > 0 || terminalOwner.nativeSelectionInteractionActive else { return }
                    terminalOwner.setNativeSelectedRange(range)
                } else if terminalOwner.nativeSelectionInteractionActive {
                    terminalOwner.setNativeSelectedRange(nil)
                }
                return
            }
            guard let range = newValue as? TerminalNativeTextRange, isCurrent(range) else { return }
            Self.dictationLogger.debug("setSelectedTextRange range=\(String(describing: range.nsRange), privacy: .public) session=\(self.dictationSessionOrigin?.rawValue ?? "none", privacy: .public)")
            inputDelegate?.selectionWillChange(self)
            selectedRange = usesDeleteRepeatAnchor ? NSRange(location: 0, length: 0) : clampedRange(range.nsRange)
            inputDelegate?.selectionDidChange(self)
            notifyTextInputStateDidChange()
        }
    }

    var markedTextRange: UITextRange? {
        guard documentMode == .terminalInput else { return nil }
        guard let markedRange, markedRange.length > 0 else { return nil }
        return makeTextRange(
            start: markedRange.location,
            end: markedRange.location + markedRange.length
        )
    }

    var beginningOfDocument: UITextPosition {
        makeTextPosition(offset: 0)
    }

    var endOfDocument: UITextPosition {
        makeTextPosition(offset: activeDocumentLength)
    }

    var textInputView: UIView {
        self
    }

    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        guard prepareTerminalInputDocument() else { return }
        Self.dictationLogger.debug("setMarkedText text=\(markedText ?? "nil", privacy: .public) sel=\(selectedRange.location),\(selectedRange.length) mode=\(self.currentPrimaryLanguage, privacy: .public) session=\(self.dictationSessionOrigin?.rawValue ?? "none", privacy: .public)")
        terminalOwner?.cancelHardwareKeyRepeatForIMEComposition()
        performDocumentEdit {
            let normalized = markedText?.precomposedStringWithCanonicalMapping ?? ""
            let nsText = documentBuffer as NSString
            let replacementRange = markedRange ?? clampedRange(self.selectedRange)
            documentBuffer = nsText.replacingCharacters(in: replacementRange, with: normalized)
            let normalizedLength = (normalized as NSString).length
            if normalizedLength > 0 {
                let newMarkedRange = NSRange(location: replacementRange.location, length: normalizedLength)
                markedRange = newMarkedRange
                // The selection passed by UIKit is relative to the marked text.
                let selectionLocation = min(max(selectedRange.location, 0), normalizedLength)
                let selectionLength = min(max(selectedRange.length, 0), normalizedLength - selectionLocation)
                self.selectedRange = NSRange(
                    location: newMarkedRange.location + selectionLocation,
                    length: selectionLength
                )
            } else {
                markedRange = nil
                self.selectedRange = NSRange(location: replacementRange.location, length: 0)
            }
            if isDictationSessionActive {
                refreshDictationMarkedRange()
            }
        }
    }

    func unmarkText() {
        guard prepareTerminalInputDocument() else { return }
        Self.dictationLogger.debug("unmarkText doc=\(self.documentBuffer, privacy: .public) marked=\(String(describing: self.markedRange), privacy: .public) session=\(self.dictationSessionOrigin?.rawValue ?? "none", privacy: .public)")
        guard let marked = markedRange, marked.length > 0 else {
            markedRange = nil
            notifyTextInputStateDidChange()
            return
        }
        if isDictationSessionActive {
            // Keep the dictated span marked (unsent) so the system can keep revising
            // it; the span is committed when the session ends.
            notifyTextInputStateDidChange()
            return
        }
        // The text input model observes the composition becoming committed text and
        // sends it to the terminal.
        performDocumentEdit {
            markedRange = nil
            selectedRange = NSRange(location: marked.location + marked.length, length: 0)
        }
    }

    func text(in range: UITextRange) -> String? {
        if documentMode == .nativeSelection {
            guard let terminalOwner,
                  let range = terminalOwner.nativeSelectionSnapshot.nativeRange(from: range) else {
                return nil
            }
            return terminalOwner.nativeSelectionSnapshot.text(in: range)
        }
        guard let range = range as? TerminalNativeTextRange, isCurrent(range) else { return nil }
        let clamped = clampedTextInputRange(range.nsRange)
        let result: String
        if clamped.length > 0 {
            result = (textInputDocument as NSString).substring(with: clamped)
        } else {
            result = ""
        }
        Self.dictationLogger.debug("textIn range=\(String(describing: range.nsRange), privacy: .public) -> \(result, privacy: .public)")
        return result
    }

    func replace(_ range: UITextRange, withText text: String) {
        if documentMode == .nativeSelection {
            guard !text.isEmpty,
                  terminalOwner?.exitNativeSelectionTextInputContextForTerminalInput() == true else {
                return
            }
            _ = terminalOwner?.handleIMEProxyInsertText(text, fromIMEComposition: false)
            return
        }
        Self.dictationLogger.debug("replace range=\(String(describing: (range as? TerminalNativeTextRange)?.nsRange), privacy: .public) text=\(text, privacy: .public) doc=\(self.documentBuffer, privacy: .public) session=\(self.dictationSessionOrigin?.rawValue ?? "none", privacy: .public)")
        if let positionRange = range as? TerminalNativeTextRange, !isCurrent(positionRange) { return }
        guard let range = range as? TerminalNativeTextRange else {
            if !text.isEmpty {
                insertText(text)
            }
            return
        }
        if documentBuffer.isEmpty, text.isEmpty {
            notifyVirtualDeleteAnchorDidChange()
            terminalOwner?.imeProxyDidDeleteBackward(before: terminalOwner?.imeProxySnapshot())
            return
        }
        beginDictationSessionIfInputModeActive()
        performDocumentEdit {
            let normalized = text.precomposedStringWithCanonicalMapping
            let clamped = clampedRange(range.nsRange)
            documentBuffer = (documentBuffer as NSString).replacingCharacters(in: clamped, with: normalized)
            adjustMarkedRange(afterReplacing: clamped, insertedLength: (normalized as NSString).length)
            selectedRange = NSRange(
                location: clamped.location + (normalized as NSString).length,
                length: 0
            )
        }
    }

    func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
        guard let from = fromPosition as? TerminalNativeTextPosition,
              let to = toPosition as? TerminalNativeTextPosition, isCurrent(from), isCurrent(to) else { return nil }
        return makeTextRange(start: from.offset, end: to.offset)
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        guard let position = position as? TerminalNativeTextPosition, isCurrent(position) else { return nil }
        return makeTextPosition(
            offset: activeClampedOffset(position.offset, adding: offset)
        )
    }

    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        guard let position = position as? TerminalNativeTextPosition, isCurrent(position) else { return nil }
        switch direction {
        case .left:
            return makeTextPosition(
                offset: activeClampedOffset(position.offset, subtracting: offset)
            )
        case .right:
            return makeTextPosition(
                offset: activeClampedOffset(position.offset, adding: offset)
            )
        case .up:
            return makeTextPosition(
                offset: activeClampedOffset(
                    position.offset,
                    subtracting: saturatingProduct(offset, activeDocumentColumns)
                )
            )
        case .down:
            return makeTextPosition(
                offset: activeClampedOffset(
                    position.offset,
                    adding: saturatingProduct(offset, activeDocumentColumns)
                )
            )
        @unknown default:
            return makeTextPosition(
                offset: activeClampedOffset(position.offset, adding: offset)
            )
        }
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        guard let position = position as? TerminalNativeTextPosition,
              let other = other as? TerminalNativeTextPosition, isCurrent(position), isCurrent(other) else { return .orderedSame }
        if position.offset < other.offset { return .orderedAscending }
        if position.offset > other.offset { return .orderedDescending }
        return .orderedSame
    }

    func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
        guard let from = from as? TerminalNativeTextPosition,
              let to = toPosition as? TerminalNativeTextPosition, isCurrent(from), isCurrent(to) else { return 0 }
        return activeClampedOffset(to.offset) - activeClampedOffset(from.offset)
    }

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        guard let range = range as? TerminalNativeTextRange, isCurrent(range) else { return nil }
        switch direction {
        case .left, .up:
            return makeTextPosition(
                offset: activeClampedOffset(range.startPosition.offset)
            )
        case .right, .down:
            return makeTextPosition(
                offset: activeClampedOffset(range.endPosition.offset)
            )
        @unknown default:
            return makeTextPosition(
                offset: activeClampedOffset(range.endPosition.offset)
            )
        }
    }
}
#endif
