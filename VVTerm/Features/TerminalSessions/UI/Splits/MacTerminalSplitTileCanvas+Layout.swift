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
#endif
