#if os(iOS)
import OSLog
import UIKit

extension TerminalIMEProxyTextView {
    func insertText(_ text: String) {
        guard !text.isEmpty else { return }
        guard prepareTerminalInputDocument() else { return }
        Self.dictationLogger.debug("insertText text=\(text, privacy: .public) mode=\(self.currentPrimaryLanguage, privacy: .public) session=\(self.dictationSessionOrigin?.rawValue ?? "none", privacy: .public) doc=\(self.documentBuffer, privacy: .public)")
        beginDictationSessionIfInputModeActive()
        if let origin = dictationSessionOrigin {
            if origin == .placeholder
                || TerminalVisiblePreeditPolicy.isDictationInputMode(textInputMode?.primaryLanguage) {
                insertDictationBufferText(text)
                return
            }
            // The input mode already left dictation (notification missed or pending):
            // commit the session and handle this insertion normally.
            endDictationSession(commit: true)
        }
        _ = terminalOwner?.handleIMEProxyInsertText(text, fromIMEComposition: markedRange != nil)
    }

    /// Inserts plain text into the persistent local document. The text input model
    /// reconciles the change with the terminal by sending only the delta.
    func insertCommittedText(_ text: String) {
        guard !text.isEmpty else { return }
        performDocumentEdit {
            let normalized = text.precomposedStringWithCanonicalMapping
            let nsText = documentBuffer as NSString
            let replacementRange = markedRange ?? clampedRange(selectedRange)
            documentBuffer = nsText.replacingCharacters(in: replacementRange, with: normalized)
            markedRange = nil
            selectedRange = NSRange(
                location: replacementRange.location + (normalized as NSString).length,
                length: 0
            )
        }
    }

    /// Brackets a local document mutation with the UITextInputDelegate notifications
    /// the system keyboard relies on, then syncs the text input model.
    func performDocumentEdit(_ mutate: () -> Void) {
        inputDelegate?.textWillChange(self)
        inputDelegate?.selectionWillChange(self)
        mutate()
        inputDelegate?.selectionDidChange(self)
        inputDelegate?.textDidChange(self)
        notifyTextInputStateDidChange()
    }

    func beginDictationSessionIfInputModeActive() {
        guard dictationSessionOrigin == nil,
              TerminalVisiblePreeditPolicy.isDictationInputMode(textInputMode?.primaryLanguage) else { return }
        beginDictationSession(origin: .inputMode)
    }

    func insertDictationResult(_ dictationResult: [UIDictationPhrase]) {
        let text = dictationResult.map(\.text).joined()
        Self.dictationLogger.log("insertDictationResult phrases=\(dictationResult.count) text=\(text, privacy: .public) session=\(self.dictationSessionOrigin?.rawValue ?? "none", privacy: .public)")
        if !text.isEmpty {
            insertText(text)
        }
        endDictationSession(commit: true)
    }

    func dictationRecordingDidEnd() {
        // Recognition results can still arrive after recording stops; the buffer is
        // committed when the session ends.
        Self.dictationLogger.log("dictationRecordingDidEnd session=\(self.dictationSessionOrigin?.rawValue ?? "none", privacy: .public) doc=\(self.documentBuffer, privacy: .public)")
    }

    func dictationRecognitionFailed() {
        Self.dictationLogger.log("dictationRecognitionFailed session=\(self.dictationSessionOrigin?.rawValue ?? "none", privacy: .public) doc=\(self.documentBuffer, privacy: .public)")
        endDictationSession(commit: true)
    }

    func insertDictationResultPlaceholder() -> Any {
        Self.dictationLogger.log("insertDictationResultPlaceholder mode=\(self.currentPrimaryLanguage, privacy: .public)")
        let placeholder = NSObject()
        activeDictationPlaceholder = placeholder
        beginDictationSession(origin: .placeholder)
        return placeholder
    }

    func frame(forDictationResultPlaceholder placeholder: Any) -> CGRect {
        let rect = terminalOwner?.imeProxyCaretRect(for: endOfDocument) ?? .zero
        Self.dictationLogger.debug("frameForDictationResultPlaceholder -> \(String(describing: rect), privacy: .public)")
        return rect
    }

    func removeDictationResultPlaceholder(_ placeholder: Any, willInsertResult: Bool) {
        Self.dictationLogger.log("removeDictationResultPlaceholder willInsertResult=\(willInsertResult) session=\(self.dictationSessionOrigin?.rawValue ?? "none", privacy: .public) doc=\(self.documentBuffer, privacy: .public)")
        activeDictationPlaceholder = nil
        if !willInsertResult {
            // Recognition failed: commit whatever was buffered so far.
            endDictationSession(commit: true)
        }
        // Otherwise insertDictationResult delivers the result and ends the session.
    }

    func beginDictationSession(origin: DictationSessionOrigin = .inputMode) {
        guard dictationSessionOrigin == nil else { return }
        Self.dictationLogger.log("beginDictationSession origin=\(origin.rawValue, privacy: .public)")
        // Commit any pending IME composition so dictation starts from a clean state.
        if markedRange != nil {
            unmarkText()
        }
        dictationAnchorLocation = clampedRange(selectedRange).location
        dictationSessionOrigin = origin
    }

    func endDictationSession(commit: Bool) {
        guard let origin = dictationSessionOrigin else { return }
        Self.dictationLogger.log("endDictationSession origin=\(origin.rawValue, privacy: .public) commit=\(commit) doc=\(self.documentBuffer, privacy: .public)")
        dictationSessionOrigin = nil
        activeDictationPlaceholder = nil
        guard let marked = markedRange, marked.length > 0 else {
            markedRange = nil
            notifyTextInputStateDidChange()
            return
        }
        if commit {
            unmarkText()
        } else {
            removeMarkedSpan()
        }
    }

    private func insertDictationBufferText(_ text: String) {
        performDocumentEdit {
            let normalized = text.precomposedStringWithCanonicalMapping
            let nsText = documentBuffer as NSString
            let insertionRange = clampedRange(selectedRange)
            documentBuffer = nsText.replacingCharacters(in: insertionRange, with: normalized)
            selectedRange = NSRange(
                location: insertionRange.location + (normalized as NSString).length,
                length: 0
            )
            refreshDictationMarkedRange()
        }
    }

    /// During a dictation session everything dictated since the session anchor stays
    /// marked, so it renders as preedit and is not sent until the session ends.
    func refreshDictationMarkedRange() {
        guard isDictationSessionActive else { return }
        let documentLength = (documentBuffer as NSString).length
        let anchor = min(dictationAnchorLocation, documentLength)
        markedRange = documentLength > anchor
            ? NSRange(location: anchor, length: documentLength - anchor)
            : nil
    }

    private func removeMarkedSpan() {
        guard let marked = markedRange, marked.length > 0 else {
            markedRange = nil
            return
        }
        performDocumentEdit {
            documentBuffer = (documentBuffer as NSString).replacingCharacters(in: marked, with: "")
            markedRange = nil
            selectedRange = NSRange(location: marked.location, length: 0)
        }
    }

    func deleteBackward() {
        guard prepareTerminalInputDocument() else { return }
        Self.dictationLogger.debug("deleteBackward doc=\(self.documentBuffer, privacy: .public) session=\(self.dictationSessionOrigin?.rawValue ?? "none", privacy: .public)")
        let before = terminalOwner?.imeProxySnapshot()
        guard !documentBuffer.isEmpty else {
            notifyVirtualDeleteAnchorDidChange()
            terminalOwner?.imeProxyDidDeleteBackward(before: before)
            return
        }

        inputDelegate?.textWillChange(self)
        inputDelegate?.selectionWillChange(self)
        let nsText = documentBuffer as NSString
        let deletionRange: NSRange
        if selectedRange.length > 0 {
            deletionRange = NSIntersectionRange(selectedRange, NSRange(location: 0, length: nsText.length))
        } else if selectedRange.location > 0 {
            deletionRange = nsText.rangeOfComposedCharacterSequence(at: selectedRange.location - 1)
        } else {
            deletionRange = NSRange(location: 0, length: 0)
        }
        if deletionRange.length > 0 {
            documentBuffer = nsText.replacingCharacters(in: deletionRange, with: "")
            adjustMarkedRange(afterReplacing: deletionRange, insertedLength: 0)
            selectedRange = NSRange(location: deletionRange.location, length: 0)
        }
        inputDelegate?.selectionDidChange(self)
        inputDelegate?.textDidChange(self)
        terminalOwner?.imeProxyDidDeleteBackward(before: before)
    }

    func adjustMarkedRange(afterReplacing range: NSRange, insertedLength: Int) {
        if isDictationSessionActive {
            refreshDictationMarkedRange()
            return
        }
        guard let marked = markedRange else { return }
        let delta = insertedLength - range.length
        let markedEnd = marked.location + marked.length
        let rangeEnd = range.location + range.length
        if rangeEnd <= marked.location {
            markedRange = NSRange(location: max(marked.location + delta, 0), length: marked.length)
        } else if range.location >= markedEnd {
            // Replacement after the composition: nothing to adjust.
        } else {
            // Replacement overlaps the composition: recompute a best-effort span.
            let newStart = min(marked.location, range.location)
            let newEnd = max(markedEnd + delta, range.location + insertedLength)
            markedRange = newEnd > newStart
                ? NSRange(location: newStart, length: newEnd - newStart)
                : nil
        }
    }

    override func draw(_ rect: CGRect) {
    }
}
#endif
