import SwiftUI

extension ConnectionTerminalContainer {
    private func closeSelectedFileTab() {
        guard let selectedFileTab,
              let removedTab = fileTabManager.closeTab(selectedFileTab) else {
            return
        }
        fileBrowser.removeState(for: removedTab.id)
    }

    func serverViewTabActions() -> ServerViewTabActions {
        #if os(macOS)
        let actions = SessionListActions(
            tabManager: tabManager,
            fileTabs: fileTabManager,
            fileBrowser: fileBrowser,
            statsTabs: statsTabManager,
            statsRuntimeStore: statsDependencies.runtimeStore
        )
        return ServerViewTabActions(
            openNew: handleNewTabCommand,
            closeSelected: {
                switch selectedView {
                case .files:
                    if let selectedFileTab {
                        actions.close(.files(serverID: server.id, tabID: selectedFileTab.id))
                    }
                case .stats:
                    if let statsTab = statsTabManager.tab(for: server.id) {
                        actions.close(.stats(serverID: server.id, tabID: statsTab.id))
                    }
                case .terminal:
                    if let selectedTab {
                        // Close the focused split pane first (with confirmation,
                        // since it terminates an SSH connection); only close the
                        // whole tab once it's the last remaining pane.
                        if selectedTab.paneCount > 1 {
                            requestCloseFocusedPane()
                        } else {
                            actions.close(.terminal(serverID: server.id, tabID: selectedTab.id))
                        }
                    }
                }
            },
            selectPrevious: {
                let entries = actions.orderedDestinations(for: server, order: sessionTabOrder)
                guard let currentIndex = currentMacSidebarEntryIndex(in: entries),
                      currentIndex > 0 else { return }
                actions.select(entries[currentIndex - 1])
            },
            selectNext: {
                let entries = actions.orderedDestinations(for: server, order: sessionTabOrder)
                guard let currentIndex = currentMacSidebarEntryIndex(in: entries),
                      currentIndex < entries.count - 1 else { return }
                actions.select(entries[currentIndex + 1])
            },
            selectIndex: { index in
                let entries = actions.orderedDestinations(for: server, order: sessionTabOrder)
                guard entries.indices.contains(index) else { return }
                actions.select(entries[index])
            }
        )
        #else
        return ServerViewTabActions(
            openNew: handleNewTabCommand,
            closeSelected: {
                if selectedView == .files {
                    closeSelectedFileTab()
                } else if let selectedTab {
                    // Close the focused split pane first (with confirmation,
                    // since it terminates an SSH connection); only close the
                    // whole tab once it's the last remaining pane.
                    if selectedTab.paneCount > 1 {
                        requestCloseFocusedPane()
                    } else {
                        tabManager.closeTab(selectedTab)
                    }
                }
            },
            selectPrevious: {
                if selectedView == .files {
                    selectPreviousFileTab()
                } else {
                    selectPreviousTab()
                }
            },
            selectNext: {
                if selectedView == .files {
                    selectNextFileTab()
                } else {
                    selectNextTab()
                }
            },
            selectIndex: { index in
                if selectedView == .files {
                    selectFileTab(at: index)
                } else {
                    selectTab(at: index)
                }
            }
        )
        #endif
    }

    #if os(macOS)
    private func currentMacSidebarEntryIndex(in entries: [SessionDestination]) -> Int? {
        entries.firstIndex { entry in
            switch entry {
            case .terminal(_, let tabID):
                return selectedView == .terminal && selectedTabId == tabID
            case .files(_, let tabID):
                return selectedView == .files && selectedFileTabId == tabID
            case .stats(_, let tabID):
                return selectedView == .stats && statsTabManager.tab(for: server.id)?.id == tabID
            }
        }
    }
    #endif

    func selectTab(at index: Int) {
        guard serverTabs.indices.contains(index) else { return }
        selectedTabIdBinding.wrappedValue = serverTabs[index].id
    }

    private func selectFileTab(at index: Int) {
        guard serverFileTabs.indices.contains(index) else { return }
        fileTabManager.selectTab(serverFileTabs[index])
    }

    /// Ask before closing the focused pane (terminates its SSH connection),
    /// matching the in-pane close button's confirmation.
    func requestCloseFocusedPane() {
        guard selectedTab != nil else { return }
        platformPrepareForPaneClose()
        showingPaneCloseConfirmation = true
    }

    func closeFocusedPaneConfirmed() {
        guard let selectedTab else { return }
        tabManager.closePane(tab: selectedTab, paneId: selectedTab.focusedPaneId)
    }
}
