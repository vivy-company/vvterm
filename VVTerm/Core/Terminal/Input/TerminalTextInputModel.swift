import Foundation

nonisolated struct TerminalTextInputModel: Sendable {
    nonisolated enum SpecialKey: Equatable, Sendable {
        case enter
        case tab
        case backspace
    }

    nonisolated enum InsertOperation: Equatable, Sendable {
        case text(String)
        case specialKey(SpecialKey)
    }

    nonisolated enum Effect: Equatable, Sendable {
        case willTextChange
        case willSelectionChange
        case didTextChange
        case didSelectionChange
        case syncPreedit(String?)
        case sendText(String)
        case sendBackspaces(Int)
        case moveCursor(Int)
        case sendSpecialKey(SpecialKey)
    }

    nonisolated struct Range: Equatable, Sendable {
        var location: Int
        var length: Int

        var end: Int { location + length }
        var isEmpty: Bool { length == 0 }

        init(location: Int, length: Int) {
            self.location = max(location, 0)
            self.length = max(length, 0)
        }
    }

    nonisolated struct Projection: Equatable, Sendable {
        var text: String
        var cursorCharacterIndex: Int
    }

    var text: String
    var selectedRange: Range
    var markedRange: Range?

    init(
        text: String = "",
        selectedRange: Range = Range(location: 0, length: 0),
        markedRange: Range? = nil
    ) {
        self.text = text.precomposedStringWithCanonicalMapping
        self.selectedRange = selectedRange
        self.markedRange = markedRange
        clampState()
    }

    init(committedTextBeforeCursor: String = "", cursorIndex: Int = 0) {
        let normalized = committedTextBeforeCursor.precomposedStringWithCanonicalMapping
        let clampedCursor = min(max(cursorIndex, 0), (normalized as NSString).length)
        self.init(
            text: normalized,
            selectedRange: Range(location: clampedCursor, length: 0),
            markedRange: nil
        )
    }

    var documentLength: Int {
        (text as NSString).length
    }

    var cursorIndex: Int {
        selectedRange.end
    }

    var hasActiveIMEComposition: Bool {
        markedRange != nil
    }

    var markedTextStartIndex: Int? {
        markedRange?.location
    }

    var markedText: String {
        guard let markedRange else { return "" }
        return substring(in: markedRange) ?? ""
    }

    var markedSelectionLocation: Int {
        guard let markedRange else { return 0 }
        return max(selectedRange.location - markedRange.location, 0)
    }

    var markedSelectionLength: Int {
        guard markedRange != nil else { return 0 }
        return selectedRange.length
    }

    var committedTextBeforeCursor: String {
        let projection = committedProjection()
        let chars = Array(projection.text)
        let end = min(max(projection.cursorCharacterIndex, 0), chars.count)
        return String(chars.prefix(end))
    }

    var committedCursorCharacterIndex: Int {
        committedProjection().cursorCharacterIndex
    }

    static func insertOperation(for text: String, fromIMEComposition _: Bool) -> InsertOperation {
        if text == "\n" || text == "\r" {
            return .specialKey(.enter)
        }
        if text == "\t" {
            return .specialKey(.tab)
        }

        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if normalized.contains("\n") {
            return .text(normalized.replacingOccurrences(of: "\n", with: "\r"))
        }

        return .text(text)
    }

    mutating func handleSetSelection(location: Int, length: Int = 0) -> [Effect] {
        let oldProjection = committedProjection()
        let oldRange = selectedRange
        let newRange = clamp(range: Range(location: location, length: length))
        guard newRange != oldRange else { return [] }

        selectedRange = newRange
        clampState()

        var effects: [Effect] = [.willSelectionChange]
        effects.append(contentsOf: transitionEffects(from: oldProjection, to: committedProjection()))
        effects.append(.didSelectionChange)
        return compactEffects(effects)
    }

    mutating func handleExternalState(text: String, selectedRange: Range, markedRange: Range?) -> [Effect] {
        let oldText = self.text
        let oldSelection = self.selectedRange
        let oldMarkedRange = self.markedRange
        let oldMarkedText = self.markedText
        let oldProjection = committedProjection()

        self.text = text.precomposedStringWithCanonicalMapping
        self.selectedRange = selectedRange
        self.markedRange = markedRange
        clampState()

        let newMarkedText = self.markedText
        let newProjection = committedProjection()
        let textChanged = oldText != self.text || oldMarkedRange != self.markedRange || oldMarkedText != newMarkedText
        let selectionChanged = oldSelection != self.selectedRange

        guard textChanged || selectionChanged || oldProjection != newProjection else {
            return []
        }

        var effects: [Effect] = []
        if textChanged {
            effects.append(.willTextChange)
        }
        if selectionChanged {
            effects.append(.willSelectionChange)
        }
        if oldMarkedText != newMarkedText || oldMarkedRange != self.markedRange {
            effects.append(.syncPreedit(newMarkedText.isEmpty ? nil : newMarkedText))
        }
        effects.append(contentsOf: transitionEffects(from: oldProjection, to: newProjection))
        if textChanged {
            effects.append(.didTextChange)
        }
        if selectionChanged {
            effects.append(.didSelectionChange)
        }
        return compactEffects(effects)
    }

    mutating func handleMoveCursorLeft() -> [Effect] {
        let targetLocation: Int
        if !selectedRange.isEmpty {
            targetLocation = selectedRange.location
        } else if let previousCharacterRange = characterRange(beforeUTF16Offset: selectedRange.location) {
            targetLocation = previousCharacterRange.location
        } else {
            targetLocation = 0
        }
        return handleSetSelection(location: targetLocation, length: 0)
    }

    mutating func handleMoveCursorRight() -> [Effect] {
        let targetLocation: Int
        if !selectedRange.isEmpty {
            targetLocation = selectedRange.end
        } else if let nextCharacterRange = characterRange(afterUTF16Offset: selectedRange.location) {
            targetLocation = nextCharacterRange.end
        } else {
            targetLocation = documentLength
        }
        return handleSetSelection(location: targetLocation, length: 0)
    }

    mutating func handleMoveCursorToStart() -> [Effect] {
        handleSetSelection(location: 0, length: 0)
    }

    mutating func handleMoveCursorToEnd() -> [Effect] {
        handleSetSelection(location: documentLength, length: 0)
    }

    mutating func invalidateSession() -> [Effect] {
        guard !text.isEmpty || markedRange != nil || !selectedRange.isEmpty || selectedRange.location != 0 else {
            return []
        }

        let hadMarkedText = markedRange != nil
        text = ""
        selectedRange = Range(location: 0, length: 0)
        markedRange = nil

        var effects: [Effect] = [.willTextChange, .willSelectionChange]
        if hadMarkedText {
            effects.append(.syncPreedit(nil))
        }
        effects.append(.didTextChange)
        effects.append(.didSelectionChange)
        return compactEffects(effects)
    }

    func textInputActualContextRange() -> (start: Int, text: String)? {
        guard !text.isEmpty else { return nil }
        return (start: 0, text: text)
    }

    func substring(rangeStart: Int, rangeEnd: Int) -> String? {
        substring(in: clamp(range: Range(location: min(rangeStart, rangeEnd), length: abs(rangeEnd - rangeStart))))
    }

    func committedContextSubstring(rangeStart: Int, rangeEnd: Int) -> String? {
        let query = clamp(range: Range(location: min(rangeStart, rangeEnd), length: abs(rangeEnd - rangeStart)))
        if let markedRange, rangesOverlap(query, markedRange) {
            return nil
        }
        return substring(in: query)
    }
}
