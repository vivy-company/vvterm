import Foundation
#if os(iOS)
import UIKit

nonisolated struct TerminalNativeTextSnapshot: Sendable {
    nonisolated struct Cell: Equatable, Sendable {
        let range: NSRange
        let row: Int
        let column: Int
        let width: Int
    }

    nonisolated struct Line: Sendable {
        let text: String
        let startOffset: Int
        let utf16Length: Int
        let cells: ArraySlice<Cell>?
    }

    static let empty = TerminalNativeTextSnapshot(lines: [], cellSize: CGSize(width: 1, height: 1), columns: 1)

    let documentID: UUID
    let lines: [Line]
    let text: String
    let cellSize: CGSize
    let columns: Int
    let selectionStartIsVisible: Bool
    let selectionEndIsVisible: Bool

    private var nsText: NSString {
        text as NSString
    }

    init(lines rawLines: [String], cellSize: CGSize, columns: Int, cells: [Cell]? = nil, documentID: UUID = UUID(), selectionStartIsVisible: Bool = true, selectionEndIsVisible: Bool = true) {
        let sanitizedCellSize = CGSize(width: max(cellSize.width, 1), height: max(cellSize.height, 1))
        self.cellSize = sanitizedCellSize
        self.columns = max(columns, 1)
        self.documentID = documentID
        self.selectionStartIsVisible = selectionStartIsVisible
        self.selectionEndIsVisible = selectionEndIsVisible

        var runningOffset = 0
        var cellIndex = 0
        var builtLines: [Line] = []
        for (index, line) in rawLines.enumerated() {
            let utf16Length = (line as NSString).length
            let cellStart = cellIndex
            if let cells {
                while cellIndex < cells.count, cells[cellIndex].row == index { cellIndex += 1 }
            }
            builtLines.append(Line(
                text: line, startOffset: runningOffset, utf16Length: utf16Length,
                cells: cells.map { $0[cellStart..<cellIndex] }
            ))
            runningOffset += utf16Length
            if index < rawLines.count - 1 {
                runningOffset += 1
            }
        }

        self.lines = builtLines
        self.text = rawLines.joined(separator: "\n")
    }

    var length: Int {
        nsText.length
    }

    func clampedOffset(_ offset: Int) -> Int {
        min(max(offset, 0), length)
    }

    func clampedRange(_ range: NSRange) -> NSRange {
        let location = clampedOffset(range.location)
        let rangeLength = min(max(range.length, 0), max(length - location, 0))
        return NSRange(location: location, length: rangeLength)
    }

    func upperBound(of range: NSRange) -> Int {
        let clamped = clampedRange(range)
        let addition = clamped.location.addingReportingOverflow(clamped.length)
        return addition.overflow ? length : addition.partialValue
    }

    @MainActor func nativeRange(from range: UITextRange?) -> NSRange? {
        guard let range = range as? TerminalNativeTextRange,
              range.startPosition.documentID == documentID,
              range.endPosition.documentID == documentID else { return nil }
        return clampedRange(range.nsRange)
    }

    @MainActor func nativeRange(_ range: NSRange?) -> TerminalNativeTextRange? {
        guard let range else { return nil }
        let clamped = clampedRange(range)
        return TerminalNativeTextRange(start: clamped.location, end: upperBound(of: clamped), documentID: documentID)
    }

    func text(in range: NSRange) -> String? {
        guard length > 0 else { return nil }
        let clamped = clampedRange(range)
        guard clamped.length > 0 else { return "" }
        return nsText.substring(with: clamped)
    }

    func offset(for point: CGPoint) -> Int {
        guard !lines.isEmpty else { return 0 }
        guard point.x.isFinite, point.y.isFinite else { return 0 }
        let row = Int(min(max(floor(point.y / cellSize.height), 0), CGFloat(lines.count - 1)))
        let column = Int(min(max(floor(point.x / cellSize.width), 0), CGFloat(columns)))
        let line = lines[row]
        if let cells = line.cells {
            return cells.first { $0.column + $0.width > column }?.range.location
                ?? (line.startOffset + line.utf16Length)
        }
        return clampedOffset(line.startOffset + min(column, line.utf16Length))
    }

    func characterRange(at point: CGPoint) -> NSRange? {
        guard length > 0, !lines.isEmpty else { return nil }
        let offset = offset(for: point)
        let (lineIndex, column) = lineAndColumn(for: offset)
        let line = lines[lineIndex]
        if let cells = line.cells {
            return cells.first { NSLocationInRange(offset, $0.range) }?.range
        }
        guard line.utf16Length > 0 else { return nil }
        let clampedColumn = min(column, max(line.utf16Length - 1, 0))
        return NSRange(location: line.startOffset + clampedColumn, length: 1)
    }

    func caretRect(for offset: Int) -> CGRect {
        let (lineIndex, _) = lineAndColumn(for: offset)
        let column = gridColumn(for: offset, row: lineIndex, end: false)
        let caretWidth = max(2, cellSize.width * 0.08)
        return CGRect(
            x: CGFloat(min(column, columns)) * cellSize.width,
            y: CGFloat(lineIndex) * cellSize.height,
            width: caretWidth,
            height: cellSize.height
        ).integral
    }

    @MainActor func firstRect(for range: NSRange) -> CGRect {
        let rects = selectionRects(for: range)
        if let firstRect = rects.first?.rect {
            return firstRect
        }
        return caretRect(for: range.location)
    }

    @MainActor func selectionRects(for range: NSRange) -> [TerminalNativeSelectionRect] {
        let clamped = clampedRange(range)
        guard clamped.length > 0, !lines.isEmpty else { return [] }

        let lowerBound = clamped.location
        let upperBound = self.upperBound(of: clamped)
        var rects: [TerminalNativeSelectionRect] = []

        for (lineIndex, line) in lines.enumerated() {
            let lineStart = line.startOffset
            let lineEnd = line.startOffset + line.utf16Length
            let selectionStart = max(lowerBound, lineStart)
            let selectionEnd = min(upperBound, lineEnd)
            guard selectionEnd > selectionStart else { continue }

            let startColumn = gridColumn(for: selectionStart, row: lineIndex, end: false)
            let endColumn = gridColumn(for: selectionEnd, row: lineIndex, end: true)
            let width = max(CGFloat(endColumn - startColumn) * cellSize.width, cellSize.width)
            let rect = CGRect(
                x: CGFloat(startColumn) * cellSize.width,
                y: CGFloat(lineIndex) * cellSize.height,
                width: width,
                height: cellSize.height
            ).integral
            rects.append(
                TerminalNativeSelectionRect(
                    rect: rect,
                    containsStart: selectionStartIsVisible && selectionStart == lowerBound,
                    containsEnd: selectionEndIsVisible && selectionEnd == upperBound
                )
            )
        }

        return rects
    }

    @MainActor func searchRanges(
        query: String,
        options: UITextSearchOptions
    ) -> [NSRange] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty, length > 0 else { return [] }

        let queryLength = (normalizedQuery as NSString).length
        guard queryLength > 0 else { return [] }

        var results: [NSRange] = []
        var searchRange = NSRange(location: 0, length: length)

        while searchRange.length > 0 {
            let foundRange = nsText.range(of: normalizedQuery, options: options.stringCompareOptions, range: searchRange)
            guard foundRange.location != NSNotFound else { break }

            if matchesWordMethod(foundRange, method: options.wordMatchMethod) {
                results.append(foundRange)
            }

            let nextLocation = foundRange.location + max(foundRange.length, 1)
            guard nextLocation < length else { break }
            searchRange = NSRange(location: nextLocation, length: length - nextLocation)
        }

        return results
    }

    private func gridColumn(for offset: Int, row: Int, end: Bool) -> Int {
        guard let rowCells = lines[row].cells else {
            return min(lineAndColumn(for: offset).column, columns)
        }
        if end, let cell = rowCells.last(where: { $0.range.location < offset }) {
            return min(cell.column + cell.width, columns)
        }
        if let cell = rowCells.first(where: { NSMaxRange($0.range) > offset }) {
            return cell.column
        }
        return rowCells.last.map { min($0.column + $0.width, columns) } ?? 0
    }

    func lineAndColumn(for offset: Int) -> (line: Int, column: Int) {
        guard !lines.isEmpty else { return (0, 0) }

        let clamped = clampedOffset(offset)
        for (index, line) in lines.enumerated() {
            let lineStart = line.startOffset
            let lineEnd = line.startOffset + line.utf16Length

            if clamped < lineEnd {
                return (index, clamped - lineStart)
            }

            if clamped == lineEnd {
                return (index, line.utf16Length)
            }
        }

        let lastLine = lines[lines.count - 1]
        return (lines.count - 1, lastLine.utf16Length)
    }

    private func matchesWordMethod(_ range: NSRange, method: UITextSearchOptions.WordMatchMethod) -> Bool {
        switch method {
        case .contains:
            return true
        case .startsWith:
            return isWordBoundaryBeforeUTF16Offset(range.location)
        case .fullWord:
            return isWordBoundaryBeforeUTF16Offset(range.location)
                && isWordBoundaryAfterUTF16Offset(range.location + range.length)
        @unknown default:
            return true
        }
    }

    private func isWordBoundaryBeforeUTF16Offset(_ offset: Int) -> Bool {
        guard offset > 0, offset <= length else { return true }
        let previousCodeUnit = nsText.character(at: offset - 1)
        guard let scalar = UnicodeScalar(previousCodeUnit) else { return true }
        return !Self.wordScalars.contains(scalar)
    }

    private func isWordBoundaryAfterUTF16Offset(_ offset: Int) -> Bool {
        guard offset >= 0, offset < length else { return true }
        let nextCodeUnit = nsText.character(at: offset)
        guard let scalar = UnicodeScalar(nextCodeUnit) else { return true }
        return !Self.wordScalars.contains(scalar)
    }

    private static let wordScalars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
}
#endif
