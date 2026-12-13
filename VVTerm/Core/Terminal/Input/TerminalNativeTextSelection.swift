import Foundation

nonisolated struct TerminalNativeSelectionLifecycle: Equatable, Sendable {
    nonisolated enum Selection: Equatable, Sendable {
        case visible(NSRange)
        case outsideViewport
    }

    nonisolated enum Phase: Equatable, Sendable {
        case inactive
        case prepared(selection: Selection?, restoreTerminalInput: Bool)
        case interacting(selection: Selection?, restoreTerminalInput: Bool)
        case selected(selection: Selection, restoreTerminalInput: Bool)
        case restoringTerminalInput(id: UUID)
    }

    private(set) var phase: Phase = .inactive

    var selection: NSRange? {
        if case .visible(let range) = retainedSelection { return range }
        return nil
    }

    var hasSelection: Bool { retainedSelection != nil }

    private var retainedSelection: Selection? {
        switch phase {
        case .prepared(let selection, _), .interacting(let selection, _):
            selection
        case .selected(let range, _):
            range
        case .inactive, .restoringTerminalInput:
            nil
        }
    }

    var interactionIsActive: Bool {
        if case .interacting = phase {
            return true
        }
        return false
    }

    var keepsFirstResponder: Bool {
        switch phase {
        case .prepared, .interacting, .selected:
            true
        case .inactive, .restoringTerminalInput:
            false
        }
    }

    var shouldRefreshSnapshot: Bool {
        interactionIsActive || hasSelection
    }

    mutating func prepare(restoreTerminalInput: Bool) {
        phase = .prepared(
            selection: retainedSelection,
            restoreTerminalInput: shouldRestoreTerminalInput || restoreTerminalInput
        )
    }

    mutating func beginInteraction(restoreTerminalInput: Bool) {
        phase = .interacting(
            selection: retainedSelection,
            restoreTerminalInput: shouldRestoreTerminalInput || restoreTerminalInput
        )
    }

    mutating func endInteraction(restorationID: UUID = UUID()) -> UUID? {
        if let selection = retainedSelection {
            phase = .selected(
                selection: selection,
                restoreTerminalInput: shouldRestoreTerminalInput
            )
            return nil
        }
        return beginRestorationIfNeeded(id: restorationID)
    }

    mutating func setSelection(
        _ selection: NSRange?,
        restorationID: UUID = UUID()
    ) -> UUID? {
        setProjection(selection.flatMap { $0.length > 0 ? .visible($0) : nil }, restorationID: restorationID)
    }

    mutating func setProjection(
        _ selection: Selection?, restorationID: UUID = UUID()
    ) -> UUID? {
        switch phase {
        case .prepared(_, let restoreTerminalInput):
            phase = .prepared(selection: selection, restoreTerminalInput: restoreTerminalInput)
        case .interacting(_, let restoreTerminalInput):
            phase = .interacting(selection: selection, restoreTerminalInput: restoreTerminalInput)
        case .selected(_, let restoreTerminalInput):
            if let selection {
                phase = .selected(selection: selection, restoreTerminalInput: restoreTerminalInput)
            } else {
                return beginRestorationIfNeeded(id: restorationID)
            }
        case .inactive, .restoringTerminalInput:
            if let selection {
                phase = .selected(selection: selection, restoreTerminalInput: false)
            }
        }
        return nil
    }

    mutating func cancel() {
        phase = .inactive
    }

    mutating func completeRestoration(id: UUID) -> Bool {
        guard case .restoringTerminalInput(let pendingID) = phase,
              pendingID == id else {
            return false
        }
        phase = .inactive
        return true
    }

    private var shouldRestoreTerminalInput: Bool {
        switch phase {
        case .prepared(_, let restore),
             .interacting(_, let restore),
             .selected(_, let restore):
            restore
        case .inactive, .restoringTerminalInput:
            false
        }
    }

    private mutating func beginRestorationIfNeeded(id: UUID) -> UUID? {
        guard shouldRestoreTerminalInput else {
            phase = .inactive
            return nil
        }
        phase = .restoringTerminalInput(id: id)
        return id
    }
}

#if os(iOS)
import UIKit

final class TerminalNativeTextPosition: UITextPosition {
    let offset: Int
    let documentID: UUID?

    init(offset: Int, documentID: UUID? = nil) {
        self.offset = offset
        self.documentID = documentID
        super.init()
    }
}

final class TerminalNativeTextRange: UITextRange {
    let startPosition: TerminalNativeTextPosition
    let endPosition: TerminalNativeTextPosition

    override var start: UITextPosition { startPosition }
    override var end: UITextPosition { endPosition }
    override var isEmpty: Bool { startPosition.offset == endPosition.offset }

    var nsRange: NSRange {
        let location = max(startPosition.offset, 0)
        let end = max(endPosition.offset, location)
        let subtraction = end.subtractingReportingOverflow(location)
        return NSRange(
            location: location,
            length: subtraction.overflow ? Int.max : subtraction.partialValue
        )
    }

    init(start: Int, end: Int, documentID: UUID? = nil) {
        let lowerBound = min(start, end)
        let upperBound = max(start, end)
        self.startPosition = TerminalNativeTextPosition(offset: lowerBound, documentID: documentID)
        self.endPosition = TerminalNativeTextPosition(offset: upperBound, documentID: documentID)
        super.init()
    }
}

final class TerminalNativeSelectionRect: UITextSelectionRect {
    private let storedRect: CGRect
    private let storedContainsStart: Bool
    private let storedContainsEnd: Bool

    init(rect: CGRect, containsStart: Bool, containsEnd: Bool) {
        self.storedRect = rect
        self.storedContainsStart = containsStart
        self.storedContainsEnd = containsEnd
        super.init()
    }

    override var rect: CGRect { storedRect }
    override var writingDirection: NSWritingDirection { .leftToRight }
    override var containsStart: Bool { storedContainsStart }
    override var containsEnd: Bool { storedContainsEnd }
    override var isVertical: Bool { false }

    @available(iOS 17.4, *)
    override var transform: CGAffineTransform { .identity }
}

struct TerminalNativeFindDecoration {
    let range: NSRange
    let style: UITextSearchFoundTextStyle
}

final class TerminalNativeFindOverlayView: UIView {
    struct Highlight {
        let rect: CGRect
        let style: UITextSearchFoundTextStyle
    }

    var highlights: [Highlight] = [] {
        didSet {
            isHidden = highlights.isEmpty
            setNeedsDisplay()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isHidden = true
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }

        for highlight in highlights where highlight.style == .found {
            let path = UIBezierPath(roundedRect: highlight.rect.insetBy(dx: 1, dy: 2), cornerRadius: 4)
            context.setFillColor(UIColor.systemYellow.withAlphaComponent(0.16).cgColor)
            context.addPath(path.cgPath)
            context.fillPath()
        }

        for highlight in highlights where highlight.style == .highlighted {
            let path = UIBezierPath(roundedRect: highlight.rect.insetBy(dx: 1, dy: 1), cornerRadius: 4)
            context.setFillColor(UIColor.systemOrange.withAlphaComponent(0.24).cgColor)
            context.addPath(path.cgPath)
            context.fillPath()

            context.setStrokeColor(UIColor.systemYellow.withAlphaComponent(0.7).cgColor)
            context.setLineWidth(1)
            context.addPath(path.cgPath)
            context.strokePath()
        }
    }
}
#endif
