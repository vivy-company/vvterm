import Foundation
import Combine
import os.log

extension TerminalTabManager {
    // MARK: - Split Management

    /// Split a pane horizontally (left | right)
    func splitHorizontal(
        tab: TerminalTab,
        paneId: UUID,
        hasProAccess: Bool
    ) -> UUID? {
        splitRight(tab: tab, paneId: paneId, hasProAccess: hasProAccess)
    }

    func splitRight(tab: TerminalTab, paneId: UUID, hasProAccess: Bool) -> UUID? {
        splitPane(
            tab: tab,
            paneId: paneId,
            placement: .right,
            hasProAccess: hasProAccess
        )
    }

    func splitLeft(tab: TerminalTab, paneId: UUID, hasProAccess: Bool) -> UUID? {
        splitPane(
            tab: tab,
            paneId: paneId,
            placement: .left,
            hasProAccess: hasProAccess
        )
    }

    func splitDown(tab: TerminalTab, paneId: UUID, hasProAccess: Bool) -> UUID? {
        splitPane(
            tab: tab,
            paneId: paneId,
            placement: .down,
            hasProAccess: hasProAccess
        )
    }

    func splitUp(tab: TerminalTab, paneId: UUID, hasProAccess: Bool) -> UUID? {
        splitPane(
            tab: tab,
            paneId: paneId,
            placement: .up,
            hasProAccess: hasProAccess
        )
    }

    private func splitPane(
        tab: TerminalTab,
        paneId: UUID,
        placement: TerminalSplitPlacement,
        hasProAccess: Bool
    ) -> UUID? {
        guard hasProAccess else { return nil }
        return createSplitPane(tab: tab, paneId: paneId, placement: placement)
    }

    private func createSplitPane(tab: TerminalTab, paneId: UUID, placement: TerminalSplitPlacement) -> UUID? {
        guard let currentTab = sessionState.tab(id: tab.id, for: tab.serverId),
              let newPaneId = sessionState.createSplitPane(
                  in: currentTab,
                  paneId: paneId,
                  placement: placement,
                  remoteSessionStatus: remoteSessionCoordinator.isEnabled(for: currentTab.serverId) ? .unknown : .off
              ) else {
            logger.warning("createSplitPane: tab or pane not found")
            return nil
        }
        if let updatedTab = sessionState.tab(id: currentTab.id, for: currentTab.serverId) {
            remoteSessionCoordinator.updateFocus(for: updatedTab)
        }
        logger.info("Split pane \(paneId) \(placement.direction.rawValue), new pane: \(newPaneId)")
        return newPaneId
    }

    /// Close a pane within a tab
    func closePane(tab: TerminalTab, paneId: UUID) {
        closePane(tab: tab, paneId: paneId, intent: .explicitClose)
    }

    func closePane(
        tab: TerminalTab,
        paneId: UUID,
        intent: TerminalTeardownIntent
    ) {
        guard let removal = sessionState.removePane(in: tab, paneId: paneId) else {
            logger.warning("closePane: tab not found")
            return
        }
        switch removal {
        case .closeTab(let currentTab):
            closeTab(currentTab, intent: intent)
        case .removed(let removedPaneId, let paneState, let updatedTab):
            remoteSessionCoordinator.updateFocus(for: updatedTab)
            cleanupPane(
                removedPaneId,
                removedPaneState: paneState,
                intent: intent
            )
            logger.info("Closed pane \(removedPaneId)")
        }
    }

    func focusPane(in tab: TerminalTab, paneId: UUID) {
        // A tap on the locally focused pane can still change the remote owner.
        guard sessionState.paneState(for: paneId)?.tabId == tab.id else { return }
        transportCoordinator.focusTerminal(for: paneId)
        guard let updatedTab = sessionState.focusPane(in: tab, paneId: paneId) else { return }
        remoteSessionCoordinator.updateFocus(for: updatedTab)
    }

    func updateSplitRatio(
        in tab: TerminalTab,
        node: TerminalSplitNode,
        ratio: Double
    ) {
        guard let updatedTab = sessionState.updateSplitRatio(
            in: tab,
            node: node,
            ratio: ratio
        ) else { return }
        remoteSessionCoordinator.updateFocus(for: updatedTab)
    }

    func equalizeSplitLayout(in tab: TerminalTab) {
        guard let updatedTab = sessionState.equalizeSplitLayout(in: tab) else { return }
        remoteSessionCoordinator.updateFocus(for: updatedTab)
    }

    func isSplitZoomed(in tab: TerminalTab) -> Bool {
        guard presentationState.splitZoomedTabIds.contains(tab.id),
              let currentTab = sessionState.tab(id: tab.id, for: tab.serverId) else {
            return false
        }
        return currentTab.hasSplits
    }

    func canPerformSplitCommand(
        _ command: TerminalSplitCommand,
        in tab: TerminalTab
    ) -> Bool {
        guard let currentTab = sessionState.tab(id: tab.id, for: tab.serverId),
              currentTab.allPaneIds.contains(currentTab.focusedPaneId) else {
            return false
        }

        switch command {
        case .splitRight, .splitDown, .closeFocusedPane:
            return true
        case .toggleZoom, .selectPrevious, .selectNext, .equalize:
            return currentTab.hasSplits
        case .selectAbove:
            return currentTab.layout?.neighboringPane(
                from: currentTab.focusedPaneId,
                direction: .above
            ) != nil
        case .selectBelow:
            return currentTab.layout?.neighboringPane(
                from: currentTab.focusedPaneId,
                direction: .below
            ) != nil
        case .selectLeft:
            return currentTab.layout?.neighboringPane(
                from: currentTab.focusedPaneId,
                direction: .left
            ) != nil
        case .selectRight:
            return currentTab.layout?.neighboringPane(
                from: currentTab.focusedPaneId,
                direction: .right
            ) != nil
        case .moveDividerUp:
            return currentTab.layout?.hasDivider(
                near: currentTab.focusedPaneId,
                direction: .up
            ) == true
        case .moveDividerDown:
            return currentTab.layout?.hasDivider(
                near: currentTab.focusedPaneId,
                direction: .down
            ) == true
        case .moveDividerLeft:
            return currentTab.layout?.hasDivider(
                near: currentTab.focusedPaneId,
                direction: .left
            ) == true
        case .moveDividerRight:
            return currentTab.layout?.hasDivider(
                near: currentTab.focusedPaneId,
                direction: .right
            ) == true
        }
    }

    @discardableResult
    func performSplitCommand(
        _ command: TerminalSplitCommand,
        in tab: TerminalTab,
        hasProAccess: Bool
    ) -> TerminalSplitCommandOutcome {
        guard canPerformSplitCommand(command, in: tab),
              let currentTab = sessionState.tab(id: tab.id, for: tab.serverId) else {
            return .unavailable
        }

        switch command {
        case .splitRight:
            guard hasProAccess else { return .requiresUpgrade }
            return splitRight(
                tab: currentTab,
                paneId: currentTab.focusedPaneId,
                hasProAccess: hasProAccess
            ) == nil
                ? .unavailable
                : .performed
        case .splitDown:
            guard hasProAccess else { return .requiresUpgrade }
            return splitDown(
                tab: currentTab,
                paneId: currentTab.focusedPaneId,
                hasProAccess: hasProAccess
            ) == nil
                ? .unavailable
                : .performed
        case .closeFocusedPane:
            return .requiresCloseConfirmation
        case .toggleZoom:
            presentationState.toggleSplitZoom(for: currentTab.id)
        case .selectPrevious:
            guard let paneId = currentTab.layout?.pane(before: currentTab.focusedPaneId) else {
                return .unavailable
            }
            guard let updatedTab = sessionState.selectAdjacentPane(in: currentTab, paneId: paneId) else {
                return .unavailable
            }
            remoteSessionCoordinator.updateFocus(for: updatedTab)
        case .selectNext:
            guard let paneId = currentTab.layout?.pane(after: currentTab.focusedPaneId) else {
                return .unavailable
            }
            guard let updatedTab = sessionState.selectAdjacentPane(in: currentTab, paneId: paneId) else {
                return .unavailable
            }
            remoteSessionCoordinator.updateFocus(for: updatedTab)
        case .selectAbove:
            return selectNeighbor(in: currentTab, direction: .above)
        case .selectBelow:
            return selectNeighbor(in: currentTab, direction: .below)
        case .selectLeft:
            return selectNeighbor(in: currentTab, direction: .left)
        case .selectRight:
            return selectNeighbor(in: currentTab, direction: .right)
        case .equalize:
            guard let updatedTab = sessionState.equalizeSplitLayout(in: currentTab) else {
                return .unavailable
            }
            remoteSessionCoordinator.updateFocus(for: updatedTab)
        case .moveDividerUp:
            return moveDivider(in: currentTab, direction: .up)
        case .moveDividerDown:
            return moveDivider(in: currentTab, direction: .down)
        case .moveDividerLeft:
            return moveDivider(in: currentTab, direction: .left)
        case .moveDividerRight:
            return moveDivider(in: currentTab, direction: .right)
        }

        return .performed
    }

    private func selectNeighbor(
        in tab: TerminalTab,
        direction: TerminalSplitFocusDirection
    ) -> TerminalSplitCommandOutcome {
        guard let currentTab = sessionState.tab(id: tab.id, for: tab.serverId),
              let paneId = currentTab.layout?.neighboringPane(
                  from: currentTab.focusedPaneId,
                  direction: direction
              ) else {
            return .unavailable
        }
        guard let updatedTab = sessionState.selectAdjacentPane(in: currentTab, paneId: paneId) else {
            return .unavailable
        }
        remoteSessionCoordinator.updateFocus(for: updatedTab)
        return .performed
    }

    private func moveDivider(
        in tab: TerminalTab,
        direction: TerminalSplitResizeDirection
    ) -> TerminalSplitCommandOutcome {
        guard let updatedTab = sessionState.moveDivider(in: tab, direction: direction) else {
            return .unavailable
        }
        remoteSessionCoordinator.updateFocus(for: updatedTab)
        return .performed
    }
}
