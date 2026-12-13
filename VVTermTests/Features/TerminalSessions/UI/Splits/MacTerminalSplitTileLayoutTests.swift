#if os(macOS)
import CoreGraphics
import Foundation
import Testing
@testable import VVTerm

struct MacTerminalSplitTileLayoutTests {
    @Test
    func resolvesSinglePaneWhenLayoutIsNil() {
        let rootId = UUID()
        let resolved = TerminalSplitTileLayout.resolve(
            layout: nil,
            rootPaneId: rootId,
            focusedPaneId: rootId,
            isSplitZoomed: false,
            in: CGSize(width: 1000, height: 600)
        )

        #expect(!resolved.hasSplits)
        #expect(resolved.dividers.isEmpty)
        #expect(resolved.panes.count == 1)
        #expect(resolved.panes[0].id == rootId)
        #expect(resolved.panes[0].rect == CGRect(x: 0, y: 0, width: 1000, height: 600))
        #expect(resolved.panes[0].position == .root(hasSplits: false))
        #expect(!resolved.panes[0].isClosing)
    }

    @Test
    func narrowTopLeftPaneKeepsRoomForWindowControlsAndMenu() {
        let left = UUID()
        let right = UUID()
        let node = TerminalSplitNode.split(.init(
            direction: .horizontal, ratio: 0.1, left: .leaf(paneId: left), right: .leaf(paneId: right)
        ))
        let result = TerminalSplitTileLayout.resolve(
            layout: node, rootPaneId: left, focusedPaneId: left, isSplitZoomed: false,
            in: CGSize(width: 1000, height: 600)
        )
        let inset = MacWindowChromeMetrics.default.collapsedDetailLeadingInset
        #expect(result.panes[0].rect.width >= inset + 8 + 26)
        #expect(result.panes[1].rect.maxX == 1000)
        #expect(abs(result.dividers[0].center.x - result.dividers[0].ratio * 1000) < 0.001)
    }

    @Test
    func resolvesHorizontalSplitPanesAndDivider() {
        let leftId = UUID()
        let rightId = UUID()
        let layout = TerminalSplitNode.split(.init(
            direction: .horizontal,
            ratio: 0.5,
            left: .leaf(paneId: leftId),
            right: .leaf(paneId: rightId)
        ))

        let resolved = TerminalSplitTileLayout.resolve(
            layout: layout,
            rootPaneId: leftId,
            focusedPaneId: rightId,
            isSplitZoomed: false,
            in: CGSize(width: 1000, height: 600),
            dividerThickness: 2
        )

        #expect(resolved.hasSplits)
        #expect(resolved.dividers.count == 1)
        #expect(resolved.dividers[0].center == CGPoint(x: 500, y: 300))
        #expect(resolved.panes.count == 2)
        #expect(resolved.panes[0].id == leftId)
        #expect(resolved.panes[0].rect == CGRect(x: 0, y: 0, width: 499, height: 600))
        #expect(resolved.panes[0].position == MacTerminalPaneChromePosition(isTopLeft: true, isTopEdge: true, hasSplits: true))
        #expect(resolved.panes[1].id == rightId)
        #expect(resolved.panes[1].rect == CGRect(x: 501, y: 0, width: 499, height: 600))
        #expect(resolved.panes[1].position == MacTerminalPaneChromePosition(isTopLeft: false, isTopEdge: true, hasSplits: true))
    }

    @Test
    func closingSecondPaneExpandsSurvivorWhileKeepingClosingTileInPlace() {
        let leftId = UUID()
        let rightId = UUID()
        let layout = TerminalSplitNode.split(.init(
            direction: .horizontal,
            ratio: 0.5,
            left: .leaf(paneId: leftId),
            right: .leaf(paneId: rightId)
        ))
        let canvas = CGSize(width: 1000, height: 600)

        let resolved = TerminalSplitTileLayout.resolve(
            layout: layout,
            rootPaneId: leftId,
            focusedPaneId: rightId,
            isSplitZoomed: false,
            closingPaneId: rightId,
            in: canvas,
            dividerThickness: 2
        )

        #expect(!resolved.hasSplits)
        #expect(resolved.dividers.isEmpty)
        #expect(resolved.panes.count == 2)

        let survivor = resolved.panes.first { $0.id == leftId }
        let closing = resolved.panes.first { $0.id == rightId }

        #expect(survivor?.rect == CGRect(x: 0, y: 0, width: 1000, height: 600))
        #expect(survivor?.position == .root(hasSplits: false))
        #expect(survivor?.isClosing == false)

        #expect(closing?.rect == CGRect(x: 501, y: 0, width: 499, height: 600))
        #expect(closing?.isClosing == true)
    }

    @Test
    func closingNestedPaneReclaimsSiblingSpaceAndRemovesObsoleteDivider() {
        let leftId = UUID()
        let topRightId = UUID()
        let bottomRightId = UUID()
        let layout = TerminalSplitNode.split(.init(
            direction: .horizontal,
            ratio: 0.5,
            left: .leaf(paneId: leftId),
            right: .split(.init(
                direction: .vertical,
                ratio: 0.5,
                left: .leaf(paneId: topRightId),
                right: .leaf(paneId: bottomRightId)
            ))
        ))

        let resolved = TerminalSplitTileLayout.resolve(
            layout: layout,
            rootPaneId: leftId,
            focusedPaneId: topRightId,
            isSplitZoomed: false,
            closingPaneId: topRightId,
            in: CGSize(width: 1000, height: 600),
            dividerThickness: 2
        )

        #expect(resolved.hasSplits)
        #expect(resolved.dividers.count == 1)
        #expect(resolved.dividers[0].direction == .horizontal)

        let bottomSurvivor = resolved.panes.first { $0.id == bottomRightId }
        let closingTop = resolved.panes.first { $0.id == topRightId }

        #expect(bottomSurvivor?.rect == CGRect(x: 501, y: 0, width: 499, height: 600))
        #expect(bottomSurvivor?.isClosing == false)
        #expect(closingTop?.rect == CGRect(x: 501, y: 0, width: 499, height: 299))
        #expect(closingTop?.isClosing == true)
    }

    @Test
    func closingZoomedPaneKeepsClosingTileAtRootAndRevealsSurvivorAtRoot() {
        let leftId = UUID()
        let rightId = UUID()
        let layout = TerminalSplitNode.split(.init(
            direction: .horizontal,
            ratio: 0.5,
            left: .leaf(paneId: leftId),
            right: .leaf(paneId: rightId)
        ))
        let canvas = CGSize(width: 1000, height: 600)

        let resolved = TerminalSplitTileLayout.resolve(
            layout: layout,
            rootPaneId: leftId,
            focusedPaneId: rightId,
            isSplitZoomed: true,
            closingPaneId: rightId,
            in: canvas,
            dividerThickness: 2
        )

        let survivor = resolved.panes.first { $0.id == leftId }
        let closing = resolved.panes.first { $0.id == rightId }

        #expect(survivor?.rect == CGRect(x: 0, y: 0, width: 1000, height: 600))
        #expect(survivor?.isClosing == false)
        #expect(closing?.rect == CGRect(x: 0, y: 0, width: 1000, height: 600))
        #expect(closing?.isClosing == true)
    }

    @Test
    func unknownClosingPaneIdIsIgnored() {
        let leftId = UUID()
        let rightId = UUID()
        let layout = TerminalSplitNode.split(.init(
            direction: .horizontal,
            ratio: 0.5,
            left: .leaf(paneId: leftId),
            right: .leaf(paneId: rightId)
        ))

        let resolved = TerminalSplitTileLayout.resolve(
            layout: layout,
            rootPaneId: leftId,
            focusedPaneId: leftId,
            isSplitZoomed: false,
            closingPaneId: UUID(),
            in: CGSize(width: 1000, height: 600)
        )

        #expect(resolved.hasSplits)
        #expect(resolved.panes.count == 2)
        #expect(resolved.panes.allSatisfy { !$0.isClosing })
    }

    @Test
    func dividerDragPolicyComputesAndClampsRatios() {
        let rect = CGRect(x: 0, y: 0, width: 1000, height: 600)

        let horizontal = TerminalSplitDividerDragPolicy.ratio(
            direction: .horizontal,
            startRatio: 0.5,
            parentRect: rect,
            deltaX: 100,
            deltaY: 0
        )
        #expect(horizontal == 0.6)

        let vertical = TerminalSplitDividerDragPolicy.ratio(
            direction: .vertical,
            startRatio: 0.5,
            parentRect: rect,
            deltaX: 0,
            deltaY: -120
        )
        #expect(vertical == 0.3)

        let clampedMin = TerminalSplitDividerDragPolicy.ratio(
            direction: .horizontal,
            startRatio: 0.5,
            parentRect: rect,
            deltaX: -900,
            deltaY: 0
        )
        #expect(clampedMin == 0.1)

        let clampedMax = TerminalSplitDividerDragPolicy.ratio(
            direction: .horizontal,
            startRatio: 0.5,
            parentRect: rect,
            deltaX: 900,
            deltaY: 0
        )
        #expect(clampedMax == 0.9)
    }

    @Test
    func hoverFocusPolicyRequiresSettingSplitsAndIdlePointer() {
        #expect(
            MacTerminalPaneHoverFocusPolicy.shouldFocus(
                settingEnabled: true,
                hasSplits: true,
                isHovering: true,
                isAlreadyFocused: false,
                isHiddenOrClosing: false,
                isDraggingDivider: false,
                isApplicationActive: true,
                hasAttachedSheet: false,
                hasPressedMouseButtons: false
            )
        )
        #expect(
            !MacTerminalPaneHoverFocusPolicy.shouldFocus(
                settingEnabled: false,
                hasSplits: true,
                isHovering: true,
                isAlreadyFocused: false,
                isHiddenOrClosing: false,
                isDraggingDivider: false,
                isApplicationActive: true,
                hasAttachedSheet: false,
                hasPressedMouseButtons: false
            )
        )
        #expect(
            !MacTerminalPaneHoverFocusPolicy.shouldFocus(
                settingEnabled: true,
                hasSplits: true,
                isHovering: true,
                isAlreadyFocused: false,
                isHiddenOrClosing: false,
                isDraggingDivider: true,
                isApplicationActive: true,
                hasAttachedSheet: false,
                hasPressedMouseButtons: false
            )
        )
        #expect(
            !MacTerminalPaneHoverFocusPolicy.shouldFocus(
                settingEnabled: true,
                hasSplits: true,
                isHovering: true,
                isAlreadyFocused: false,
                isHiddenOrClosing: false,
                isDraggingDivider: false,
                isApplicationActive: true,
                hasAttachedSheet: false,
                hasPressedMouseButtons: true
            )
        )
        #expect(
            !MacTerminalPaneHoverFocusPolicy.shouldFocus(
                settingEnabled: true,
                hasSplits: true,
                isHovering: true,
                isAlreadyFocused: false,
                isHiddenOrClosing: false,
                isDraggingDivider: false,
                isApplicationActive: false,
                hasAttachedSheet: false,
                hasPressedMouseButtons: false
            )
        )
        #expect(
            !MacTerminalPaneHoverFocusPolicy.shouldFocus(
                settingEnabled: true,
                hasSplits: true,
                isHovering: true,
                isAlreadyFocused: false,
                isHiddenOrClosing: false,
                isDraggingDivider: false,
                isApplicationActive: true,
                hasAttachedSheet: true,
                hasPressedMouseButtons: false
            )
        )
    }
}
#endif
