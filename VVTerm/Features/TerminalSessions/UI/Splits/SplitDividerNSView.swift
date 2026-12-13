#if os(macOS)
import AppKit
import Combine
import QuartzCore
import SwiftUI

final class SplitDividerNSView: NSView {
    var currentDivider: TerminalSplitTileLayout.DividerItem {
        didSet {
            if oldValue.direction != currentDivider.direction {
                window?.invalidateCursorRects(for: self)
            }
        }
    }
    var restColor: NSColor
    var onDraggingChange: ((Bool) -> Void)?
    var onUpdateRatio: ((TerminalSplitNode, Double) -> Void)?
    var onEqualize: (() -> Void)?

    private let lineLayer = CALayer()
    private var trackingArea: NSTrackingArea?
    private var isHovering = false
    private var isDragging = false
    private var pushedDragCursor = false
    private var dragStartScreenPoint: NSPoint = .zero
    private var dragStartRatio: Double = 0.5
    private var dragParentRect: CGRect = .zero

    private static let restThickness: CGFloat = 1
    private static let activeThickness: CGFloat = 3

    init(divider: TerminalSplitTileLayout.DividerItem, restColor: NSColor) {
        self.currentDivider = divider
        self.restColor = restColor
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(lineLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not implemented")
    }

    override var mouseDownCanMoveWindow: Bool { false }

    private var resizeCursor: NSCursor {
        switch currentDivider.direction {
        case .horizontal: .resizeLeftRight
        case .vertical: .resizeUpDown
        }
    }

    override func layout() {
        super.layout()
        refreshAppearance(animated: false)
    }

    override func updateTrackingAreas() {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard !isHidden else { return }
        addCursorRect(bounds, cursor: resizeCursor)
    }

    override func cursorUpdate(with event: NSEvent) {
        guard !isHidden else {
            super.cursorUpdate(with: event)
            return
        }
        resizeCursor.set()
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isHidden else { return }
        isHovering = true
        resizeCursor.set()
        refreshAppearance(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        if !isDragging {
            refreshAppearance(animated: true)
            window?.invalidateCursorRects(for: self)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard !isHidden else { return }
        if event.clickCount == 2 {
            onEqualize?()
            return
        }

        isDragging = true
        dragStartScreenPoint = NSEvent.mouseLocation
        dragStartRatio = currentDivider.ratio
        dragParentRect = currentDivider.parentRect
        if !pushedDragCursor {
            resizeCursor.push()
            pushedDragCursor = true
        }
        onDraggingChange?(true)
        refreshAppearance(animated: true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let currentPoint = NSEvent.mouseLocation
        let deltaX = currentPoint.x - dragStartScreenPoint.x
        // AppKit screen Y increases upward while SwiftUI split layout Y increases downward.
        let deltaY = dragStartScreenPoint.y - currentPoint.y

        guard let newRatio = TerminalSplitDividerDragPolicy.ratio(
            direction: currentDivider.direction,
            startRatio: dragStartRatio,
            parentRect: dragParentRect,
            deltaX: deltaX,
            deltaY: deltaY,
            minimum: currentDivider.minimum
        ) else {
            return
        }
        onUpdateRatio?(currentDivider.node, newRatio)
    }

    override func mouseUp(with event: NSEvent) {
        endDrag()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            isHovering = false
            endDrag()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    func refreshAppearance(animated: Bool) {
        let isActive = isDragging || isHovering
        let thickness = isActive ? Self.activeThickness : Self.restThickness
        let targetFrame: CGRect
        switch currentDivider.direction {
        case .horizontal:
            targetFrame = CGRect(
                x: (bounds.width - thickness) / 2,
                y: 0,
                width: thickness,
                height: bounds.height
            )
        case .vertical:
            targetFrame = CGRect(
                x: 0,
                y: (bounds.height - thickness) / 2,
                width: bounds.width,
                height: thickness
            )
        }

        let targetColor: NSColor
        if isDragging {
            targetColor = .controlAccentColor
        } else if isHovering {
            targetColor = NSColor.controlAccentColor.withAlphaComponent(0.75)
        } else {
            targetColor = restColor
        }

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.12)
        lineLayer.frame = targetFrame
        lineLayer.cornerRadius = isActive ? thickness / 2 : 0
        lineLayer.backgroundColor = targetColor.cgColor
        CATransaction.commit()
    }

    func resetInteractionState() {
        isHovering = false
        endDrag()
    }

    private func endDrag() {
        guard isDragging || pushedDragCursor else { return }
        isDragging = false
        if pushedDragCursor {
            NSCursor.pop()
            pushedDragCursor = false
        }
        onDraggingChange?(false)
        refreshAppearance(animated: true)
        window?.invalidateCursorRects(for: self)
    }
}
#endif
