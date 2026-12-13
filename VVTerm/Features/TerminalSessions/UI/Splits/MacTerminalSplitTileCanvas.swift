#if os(macOS)
import AppKit
import Combine
import QuartzCore
import SwiftUI

enum MacTerminalSplitTileAnimation {
    static let closingScale: CGFloat = 0.90
    static let spring: Animation = .spring(response: 0.28, dampingFraction: 0.86)
}

nonisolated enum MacTerminalPaneHoverFocusPolicy {
    static func shouldFocus(
        settingEnabled: Bool,
        hasSplits: Bool,
        isHovering: Bool,
        isAlreadyFocused: Bool,
        isHiddenOrClosing: Bool,
        isDraggingDivider: Bool,
        isApplicationActive: Bool,
        hasAttachedSheet: Bool,
        hasPressedMouseButtons: Bool
    ) -> Bool {
        settingEnabled
            && hasSplits
            && isHovering
            && !isAlreadyFocused
            && !isHiddenOrClosing
            && !isDraggingDivider
            && isApplicationActive
            && !hasAttachedSheet
            && !hasPressedMouseButtons
    }
}

nonisolated enum TerminalSplitDividerDragPolicy {
    static let minPaneSize: CGFloat = 60

    struct Minimum: Equatable, Sendable {
        var first: CGFloat = minPaneSize
        var second: CGFloat = minPaneSize
    }

    static func ratio(
        direction: TerminalSplitDirection,
        startRatio: Double,
        parentRect: CGRect,
        deltaX: CGFloat,
        deltaY: CGFloat,
        minimum: Minimum = Minimum()
    ) -> Double? {
        let axisLength: CGFloat
        let delta: CGFloat
        switch direction {
        case .horizontal:
            axisLength = parentRect.width
            delta = deltaX
        case .vertical:
            axisLength = parentRect.height
            delta = deltaY
        }
        guard axisLength.isFinite, axisLength > 0, delta.isFinite, startRatio.isFinite else {
            return nil
        }

        let proposed = startRatio + Double(delta / axisLength)
        let bounded = TerminalSplitNode.clampedRatio(proposed)
        let total = minimum.first + minimum.second
        if total > axisLength {
            return TerminalSplitNode.clampedRatio(Double(minimum.first / total))
        }
        return min(max(bounded, Double(minimum.first / axisLength)), Double(1 - minimum.second / axisLength))
    }
}

nonisolated struct TerminalSplitTileLayout: Equatable, Sendable {
    struct Pane: Identifiable, Equatable, Sendable {
        let id: UUID
        let rect: CGRect
        let position: MacTerminalPaneChromePosition
        let isClosing: Bool

        init(
            id: UUID,
            rect: CGRect,
            position: MacTerminalPaneChromePosition,
            isClosing: Bool = false
        ) {
            self.id = id
            self.rect = rect
            self.position = position
            self.isClosing = isClosing
        }
    }

    struct DividerItem: Identifiable, Equatable, Sendable {
        let id: String
        let node: TerminalSplitNode
        let direction: TerminalSplitDirection
        let ratio: Double
        let parentRect: CGRect
        let minimum: TerminalSplitDividerDragPolicy.Minimum
        let center: CGPoint
        let visibleSize: CGSize
        let hitSize: CGSize
    }

    let panes: [Pane]
    let dividers: [DividerItem]
    let hasSplits: Bool

    static func resolve(
        layout: TerminalSplitNode?,
        rootPaneId: UUID,
        focusedPaneId: UUID,
        isSplitZoomed: Bool,
        closingPaneId: UUID? = nil,
        in size: CGSize,
        leadingInset: CGFloat = MacWindowChromeMetrics.default.collapsedDetailLeadingInset,
        dividerThickness: CGFloat = 1,
        dividerHitThickness: CGFloat = 10
    ) -> TerminalSplitTileLayout {
        let width = size.width.isFinite ? max(size.width, 0) : 0
        let height = size.height.isFinite ? max(size.height, 0) : 0
        let rootRect = CGRect(x: 0, y: 0, width: width, height: height)

        guard let layout else {
            return TerminalSplitTileLayout(
                panes: [
                    Pane(
                        id: rootPaneId,
                        rect: rootRect,
                        position: .root(hasSplits: false)
                    )
                ],
                dividers: [],
                hasSplits: false
            )
        }

        if let closingPaneId,
           layout.findPane(closingPaneId),
           let survivingLayout = layout.removingPane(closingPaneId)?.equalized() {
            let preClose = resolveNode(
                layout,
                rootRect: rootRect,
                focusedPaneId: focusedPaneId,
                isSplitZoomed: isSplitZoomed,
                dividerThickness: dividerThickness,
                dividerHitThickness: dividerHitThickness,
                leadingInset: leadingInset
            )
            let survivingZoomed = isSplitZoomed && focusedPaneId != closingPaneId
            let surviving = resolveNode(
                survivingLayout,
                rootRect: rootRect,
                focusedPaneId: focusedPaneId,
                isSplitZoomed: survivingZoomed,
                dividerThickness: dividerThickness,
                dividerHitThickness: dividerHitThickness,
                leadingInset: leadingInset
            )

            var panes = surviving.panes
            if let closingPane = preClose.panes.first(where: { $0.id == closingPaneId }) {
                panes.append(
                    Pane(
                        id: closingPane.id,
                        rect: closingPane.rect,
                        position: closingPane.position,
                        isClosing: true
                    )
                )
            }

            return TerminalSplitTileLayout(
                panes: panes,
                dividers: surviving.dividers,
                hasSplits: surviving.hasSplits
            )
        }

        return resolveNode(
            layout,
            rootRect: rootRect,
            focusedPaneId: focusedPaneId,
            isSplitZoomed: isSplitZoomed,
            dividerThickness: dividerThickness,
            dividerHitThickness: dividerHitThickness,
            leadingInset: leadingInset
        )
    }

    private static func resolveNode(
        _ layout: TerminalSplitNode,
        rootRect: CGRect,
        focusedPaneId: UUID,
        isSplitZoomed: Bool,
        dividerThickness: CGFloat,
        dividerHitThickness: CGFloat,
        leadingInset: CGFloat
    ) -> TerminalSplitTileLayout {
        let hasSplits = layout.allPaneIds().count > 1
        var panes: [Pane] = []
        var dividers: [DividerItem] = []

        func walk(
            _ node: TerminalSplitNode,
            rect: CGRect,
            position: MacTerminalPaneChromePosition,
            path: String
        ) {
            switch node {
            case .leaf(let paneId):
                let effectiveRect: CGRect
                let effectivePosition: MacTerminalPaneChromePosition
                if isSplitZoomed && hasSplits && paneId == focusedPaneId {
                    effectiveRect = rootRect
                    effectivePosition = .root(hasSplits: false)
                } else {
                    effectiveRect = rect
                    effectivePosition = position
                }
                panes.append(
                    Pane(
                        id: paneId,
                        rect: effectiveRect,
                        position: effectivePosition
                    )
                )

            case .split(let split):
                let reserved = position.isTopLeft && split.direction == .horizontal ? leadingInset : 0
                let unit = TerminalSplitDividerDragPolicy.minPaneSize
                let minimum = TerminalSplitDividerDragPolicy.Minimum(
                    first: reserved + unit * CGFloat(split.left.weight(for: split.direction)),
                    second: unit * CGFloat(split.right.weight(for: split.direction))
                )
                let clampedRatio = TerminalSplitDividerDragPolicy.ratio(
                    direction: split.direction, startRatio: split.ratio, parentRect: rect,
                    deltaX: 0, deltaY: 0, minimum: minimum
                ) ?? 0.5
                let ratio = CGFloat(clampedRatio)
                let halfDivider = dividerThickness / 2
                let childPositions = position.children(for: split.direction)

                switch split.direction {
                case .horizontal:
                    let splitX = rect.minX + rect.width * ratio
                    let leftWidth = max(0, splitX - rect.minX - halfDivider)
                    let rightX = min(rect.maxX, splitX + halfDivider)
                    let rightWidth = max(0, rect.maxX - rightX)
                    let leftRect = CGRect(x: rect.minX, y: rect.minY, width: leftWidth, height: rect.height)
                    let rightRect = CGRect(x: rightX, y: rect.minY, width: rightWidth, height: rect.height)

                    dividers.append(
                        DividerItem(
                            id: path,
                            node: node,
                            direction: .horizontal,
                            ratio: clampedRatio,
                            parentRect: rect,
                            minimum: minimum,
                            center: CGPoint(x: splitX, y: rect.midY),
                            visibleSize: CGSize(width: dividerThickness, height: rect.height),
                            hitSize: CGSize(width: dividerHitThickness, height: rect.height)
                        )
                    )

                    walk(split.left, rect: leftRect, position: childPositions.first, path: path + ".L")
                    walk(split.right, rect: rightRect, position: childPositions.second, path: path + ".R")

                case .vertical:
                    let splitY = rect.minY + rect.height * ratio
                    let topHeight = max(0, splitY - rect.minY - halfDivider)
                    let bottomY = min(rect.maxY, splitY + halfDivider)
                    let bottomHeight = max(0, rect.maxY - bottomY)
                    let topRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: topHeight)
                    let bottomRect = CGRect(x: rect.minX, y: bottomY, width: rect.width, height: bottomHeight)

                    dividers.append(
                        DividerItem(
                            id: path,
                            node: node,
                            direction: .vertical,
                            ratio: clampedRatio,
                            parentRect: rect,
                            minimum: minimum,
                            center: CGPoint(x: rect.midX, y: splitY),
                            visibleSize: CGSize(width: rect.width, height: dividerThickness),
                            hitSize: CGSize(width: rect.width, height: dividerHitThickness)
                        )
                    )

                    walk(split.left, rect: topRect, position: childPositions.first, path: path + ".T")
                    walk(split.right, rect: bottomRect, position: childPositions.second, path: path + ".B")
                }
            }
        }

        walk(layout, rect: rootRect, position: .root(hasSplits: hasSplits), path: "root")
        return TerminalSplitTileLayout(panes: panes, dividers: dividers, hasSplits: hasSplits)
    }
}

/// Coordinates the two-phase Hyprland-style split-pane close animation on macOS:
/// shrinks/fades the closing pane while surviving panes smoothly reclaim its
/// space, then commits the actual teardown once the spring settles.
@MainActor
final class MacTerminalPaneCloseAnimator: ObservableObject {
    private struct PendingClosure {
        let tab: TerminalTab
        let paneId: UUID
        let tabManager: TerminalTabManager
    }

    @Published private var pendingClosures: [UUID: PendingClosure] = [:]

    func closingPaneId(for tabId: UUID) -> UUID? {
        pendingClosures[tabId]?.paneId
    }

    func animateClose(
        tab: TerminalTab,
        paneId: UUID,
        tabManager: TerminalTabManager,
        reduceMotion: Bool
    ) {
        finalizePendingClose(for: tab.id)
        guard let liveTab = tabManager.sessionState.tab(id: tab.id, for: tab.serverId),
              liveTab.allPaneIds.contains(paneId) else { return }

        guard !reduceMotion, liveTab.hasSplits else {
            tabManager.closePane(tab: liveTab, paneId: paneId)
            return
        }
        let id = tab.id
        let pending = PendingClosure(tab: liveTab, paneId: paneId, tabManager: tabManager)
        if #available(macOS 14, *) {
            withAnimation(MacTerminalSplitTileAnimation.spring, completionCriteria: .removed) {
                pendingClosures[id] = pending
            } completion: { [weak self] in
                self?.animationFinished(for: id, paneId: paneId)
            }
        } else {
            // The tile reports when its scale reaches the final value on macOS 13.
            withAnimation(MacTerminalSplitTileAnimation.spring) {
                pendingClosures[id] = pending
            }
        }
    }

    func animationFinished(for tabId: UUID, paneId: UUID) {
        guard closingPaneId(for: tabId) == paneId else { return }
        finalizePendingClose(for: tabId)
    }

    func finalizePendingClose(for tabId: UUID) {
        guard let pending = pendingClosures.removeValue(forKey: tabId) else { return }
        pending.tabManager.closePane(tab: pending.tab, paneId: pending.paneId)
    }

    func finalizeAll() {
        for tabId in Array(pendingClosures.keys) {
            finalizePendingClose(for: tabId)
        }
    }
}

/// Interpolates a tile's origin and size smoothly on the active SwiftUI animation
/// curve rather than snapping frame changes on frame 1.
private struct AnimatableTileRectModifier: ViewModifier, Animatable {
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var height: CGFloat
    var scale: CGFloat
    var opacity: Double
    let onCloseFinished: () -> Void

    var animatableData: AnimatablePair<
        AnimatablePair<CGFloat, CGFloat>,
        AnimatablePair<
            AnimatablePair<CGFloat, CGFloat>,
            AnimatablePair<CGFloat, Double>
        >
    > {
        get {
            AnimatablePair(
                AnimatablePair(x, y),
                AnimatablePair(
                    AnimatablePair(width, height),
                    AnimatablePair(scale, opacity)
                )
            )
        }
        set {
            x = newValue.first.first
            y = newValue.first.second
            width = newValue.second.first.first
            height = newValue.second.first.second
            scale = newValue.second.second.first
            opacity = newValue.second.second.second
        }
    }

    func body(content: Content) -> some View {
        let safeWidth = max(width, 0)
        let safeHeight = max(height, 0)
        content
            .frame(width: safeWidth, height: safeHeight)
            .scaleEffect(scale)
            .opacity(opacity)
            .position(x: x + safeWidth / 2, y: y + safeHeight / 2)
            .onChange(of: scale == MacTerminalSplitTileAnimation.closingScale) { finished in
                if #unavailable(macOS 14), finished { onCloseFinished() }
            }
    }
}

/// Flat Hyprland-style tiling canvas for macOS terminal splits.
/// Keeps every pane's view identity stable across splits, closes, and zooms so
/// SwiftUI smoothly interpolates pane rects and pop-in/out transitions without
/// tearing down Ghostty Metal surfaces.
struct MacTerminalSplitTileCanvas<PaneContent: View>: View {
    let layout: TerminalSplitNode?
    let rootPaneId: UUID
    let focusedPaneId: UUID
    let isSplitZoomed: Bool
    let closingPaneId: UUID?
    let onCloseFinished: (UUID) -> Void
    let dividerColor: Color
    let onFocusPane: (UUID) -> Void
    let onUpdateRatio: (TerminalSplitNode, Double) -> Void
    let onEqualize: () -> Void
    @ViewBuilder let paneContent: (UUID, MacTerminalPaneChromePosition) -> PaneContent

    @AppStorage(TerminalDefaults.focusPaneOnHoverKey) private var focusPaneOnHover = TerminalDefaults.defaultFocusPaneOnHover
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var windowChrome: MacWindowChromeState
    @State private var isDraggingDivider = false

    private struct LayoutAnimationKey: Equatable {
        let layout: TerminalSplitNode?
        let isSplitZoomed: Bool
    }

    private var animationKey: LayoutAnimationKey {
        LayoutAnimationKey(
            layout: layout,
            isSplitZoomed: isSplitZoomed
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let resolved = TerminalSplitTileLayout.resolve(
                layout: layout,
                rootPaneId: rootPaneId,
                focusedPaneId: focusedPaneId,
                isSplitZoomed: isSplitZoomed,
                closingPaneId: closingPaneId,
                in: proxy.size,
                leadingInset: windowChrome.isSidebarCollapsed ? windowChrome.metrics.collapsedDetailLeadingInset : 0
            )
            let zoomActive = isSplitZoomed
                && resolved.hasSplits
                && closingPaneId != focusedPaneId

            ZStack(alignment: .topLeading) {
                ForEach(resolved.panes) { pane in
                    let isHiddenByZoom = zoomActive && !pane.isClosing && pane.id != focusedPaneId
                    let scale = pane.isClosing
                        ? MacTerminalSplitTileAnimation.closingScale
                        : (isHiddenByZoom ? 0.96 : 1.0)
                    let opacity: Double = (pane.isClosing || isHiddenByZoom) ? 0 : 1
                    let insertionAnchor = UnitPoint(
                        x: proxy.size.width > 0 ? pane.rect.midX / proxy.size.width : 0.5,
                        y: proxy.size.height > 0 ? pane.rect.midY / proxy.size.height : 0.5
                    )

                    paneContent(pane.id, pane.position)
                        .onHover { hovering in
                            guard MacTerminalPaneHoverFocusPolicy.shouldFocus(
                                settingEnabled: focusPaneOnHover,
                                hasSplits: resolved.hasSplits,
                                isHovering: hovering,
                                isAlreadyFocused: pane.id == focusedPaneId,
                                isHiddenOrClosing: isHiddenByZoom || pane.isClosing,
                                isDraggingDivider: isDraggingDivider,
                                isApplicationActive: NSApp.isActive,
                                hasAttachedSheet: NSApp.keyWindow?.attachedSheet != nil,
                                hasPressedMouseButtons: NSEvent.pressedMouseButtons != 0
                            ) else { return }
                            onFocusPane(pane.id)
                        }
                        .modifier(
                            AnimatableTileRectModifier(
                                x: pane.rect.origin.x,
                                y: pane.rect.origin.y,
                                width: max(pane.rect.width, 0),
                                height: max(pane.rect.height, 0),
                                scale: scale,
                                opacity: opacity,
                                onCloseFinished: { onCloseFinished(pane.id) }
                            )
                        )
                        .allowsHitTesting(!isHiddenByZoom && !pane.isClosing)
                        .zIndex(paneZIndex(for: pane, zoomActive: zoomActive))
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .asymmetric(
                                    insertion: .scale(scale: 0.92, anchor: insertionAnchor)
                                        .combined(with: .opacity),
                                    removal: .identity
                                )
                        )
                }

                ForEach(resolved.dividers) { divider in
                    SplitDividerHitView(
                        divider: divider,
                        restColor: NSColor(dividerColor),
                        isHidden: zoomActive,
                        isDragging: $isDraggingDivider,
                        onUpdateRatio: onUpdateRatio,
                        onEqualize: onEqualize
                    )
                    .frame(width: divider.hitSize.width, height: divider.hitSize.height)
                    .position(divider.center)
                    .zIndex(1)
                }
            }
            .animation(
                reduceMotion || isDraggingDivider ? nil : MacTerminalSplitTileAnimation.spring,
                value: animationKey
            )
        }
    }

    private func paneZIndex(
        for pane: TerminalSplitTileLayout.Pane,
        zoomActive: Bool
    ) -> Double {
        if pane.isClosing {
            return 3
        }
        if zoomActive && pane.id == focusedPaneId {
            return 2
        }
        return 0
    }
}

/// AppKit-backed interactive split divider that sits above adjacent
/// `TerminalScrollView` NSViews so its 10pt grab strip always wins hit-testing,
/// displays a native resize cursor without fighting Ghostty's I-beam cursor,
/// and highlights smoothly on hover/drag.
private struct SplitDividerHitView: NSViewRepresentable {
    let divider: TerminalSplitTileLayout.DividerItem
    let restColor: NSColor
    let isHidden: Bool
    @Binding var isDragging: Bool
    let onUpdateRatio: (TerminalSplitNode, Double) -> Void
    let onEqualize: () -> Void

    func makeNSView(context: Context) -> SplitDividerNSView {
        let view = SplitDividerNSView(divider: divider, restColor: restColor)
        applyConfiguration(to: view)
        return view
    }

    func updateNSView(_ nsView: SplitDividerNSView, context: Context) {
        applyConfiguration(to: nsView)
    }

    private func applyConfiguration(to view: SplitDividerNSView) {
        view.currentDivider = divider
        view.restColor = restColor
        view.isHidden = isHidden
        if isHidden {
            view.resetInteractionState()
        }
        view.onDraggingChange = { dragging in
            if isDragging != dragging {
                isDragging = dragging
            }
        }
        view.onUpdateRatio = onUpdateRatio
        view.onEqualize = onEqualize
        view.refreshAppearance(animated: false)
    }
}

private final class SplitDividerNSView: NSView {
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
