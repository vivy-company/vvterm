#if os(macOS)
import SwiftUI
import AppKit

private struct TerminalCommandBridgeHost<Content: View>: View {
    @EnvironmentObject private var commandBridge: MacShellCommandBridge
    private let content: (MacShellCommandBridge) -> Content

    init(@ViewBuilder content: @escaping (MacShellCommandBridge) -> Content) {
        self.content = content
    }

    var body: some View {
        content(commandBridge)
    }
}

/// Keep a visited screen until its tab closes or the server changes. Its size must
/// not drive the layout of the terminal or its sibling screen.
private struct MacTabLayer<Content: View>: View {
    let isSelected: Bool
    @ViewBuilder let content: () -> Content
    @State private var hasAppeared = false

    var body: some View {
        if isSelected || hasAppeared {
            content()
                .onAppear { hasAppeared = true }
                .opacity(isSelected ? 1 : 0)
                .allowsHitTesting(isSelected)
                .accessibilityHidden(!isSelected)
                .disabled(!isSelected)
        }
    }
}

extension ConnectionTerminalContainer {
    var platformBody: some View {
        TerminalCommandBridgeHost { commandBridge in
            sharedBody
                .focusedValue(\.openTerminalTab, handleNewTabCommand)
                .focusedValue(\.serverViewTabActions, serverViewTabActions())
                .onAppear { updateCommandBridge(commandBridge) }
                .onDisappear {
                    commandBridge.clear(ownerId: server.id.uuidString)
                    macPaneCloseAnimator.finalizeAll()
                }
                .onChange(of: selectedView) { _ in updateCommandBridge(commandBridge) }
                .onChange(of: selectedTabId) { _ in updateCommandBridge(commandBridge) }
                .onChange(of: selectedTab?.focusedPaneId) { _ in updateCommandBridge(commandBridge) }
                .onChange(of: selectedTab?.layout) { _ in updateCommandBridge(commandBridge) }
                .onChange(of: terminalContent.state.splitZoomedTabIds) { _ in updateCommandBridge(commandBridge) }
                .alert(
                    disconnectAlertTitle,
                    isPresented: $showingDisconnectConfirmation
                ) {
                    Button("Cancel", role: .cancel) {}
                    Button(disconnectActionTitle, role: .destructive) {
                        disconnectFromServer()
                    }
                    .keyboardShortcut(.defaultAction)
                } message: {
                    Text(disconnectAlertMessage)
                }
                .alert("Close this terminal?", isPresented: $showingPaneCloseConfirmation) {
                    Button("Cancel", role: .cancel) {}
                    Button("Close", role: .destructive) {
                        closeFocusedPaneAnimated()
                    }
                    .keyboardShortcut(.defaultAction)
                } message: {
                    Text("The SSH connection will be terminated.")
                }
                .sheet(item: $serverFormIntent) { intent in
                    ServerFormSheet(
                        serverManager: serverManager,
                        workspace: intent.sourceServer.flatMap { sourceServer in
                            serverManager.workspaces.first { $0.id == sourceServer.workspaceId }
                        },
                        intent: intent,
                        dependencies: serverFormDependencies,
                        makeLocalDiscoveryManager: makeLocalDiscoveryManager,
                        onSave: { _ in
                            serverFormIntent = nil
                        }
                    )
                    .adaptiveSoftScrollEdges()
                    .frame(
                        minWidth: 640,
                        idealWidth: 700,
                        maxWidth: 760,
                        minHeight: 520,
                        idealHeight: 620,
                        maxHeight: 680
                    )
                }
        }
    }

    /// Publishes this server's keyboard-command actions to the command bridge,
    /// which ContentView republishes as scene focus values for the menu commands.
    private func updateCommandBridge(_ commandBridge: MacShellCommandBridge) {
        let splitActions: TerminalSplitActions?
        if selectedView == .terminal {
            splitActions = TerminalSplitActions(
                perform: performSplitCommand,
                isEnabled: { command in
                    guard let selectedTab else { return false }
                    return tabManager.canPerformSplitCommand(command, in: selectedTab)
                },
                isZoomed: {
                    guard let selectedTab else { return false }
                    return tabManager.isSplitZoomed(in: selectedTab)
                }
            )
        } else {
            splitActions = nil
        }

        commandBridge.update(
            ownerId: server.id.uuidString,
            serverViewTabActions: serverViewTabActions(),
            splitActions: splitActions,
            activeServerId: server.id,
            activePaneId: splitActions == nil ? nil : selectedTab?.focusedPaneId,
            splitLayout: splitActions == nil ? nil : selectedTab?.layout
        )
    }

    private func disconnectFromServer() {
        statsTabManager.disconnect(serverId: server.id)
        statsDependencies.runtimeStore.releaseCollector(for: server.id)
        fileBrowser.disconnect(serverId: server.id)
        fileTabManager.disconnect(serverId: server.id)
        tabManager.disconnectServer(server.id)
    }

    private func performSplitCommand(_ command: TerminalSplitCommand) {
        guard let selectedTab else { return }
        switch tabManager.performSplitCommand(
            command,
            in: selectedTab,
            hasProAccess: storeManager.allowsProFeatures
        ) {
        case .performed, .unavailable:
            break
        case .requiresUpgrade:
            showingSplitPaneUpgradeAlert = true
        case .requiresCloseConfirmation:
            requestCloseFocusedPane()
        }
    }

    private var disconnectAlertTitle: String {
        String(localized: "Disconnect Server?")
    }

    private var disconnectActionTitle: String {
        String(localized: "Disconnect")
    }

    private var disconnectAlertMessage: String {
        String(localized: "All open tabs for this server will be closed.")
    }

    private var headerForegroundColor: Color {
        if selectedView == .terminal {
            return Color.fromHex(terminalAppearanceSnapshot.activeTheme.palette.foregroundHex)
        }
        return .primary
    }

    private func closeFocusedPaneAnimated() {
        guard let selectedTab else { return }
        macPaneCloseAnimator.animateClose(
            tab: selectedTab,
            paneId: selectedTab.focusedPaneId,
            tabManager: tabManager,
            reduceMotion: accessibilityReduceMotion
        )
    }

    private var macPaneChromeActions: MacTerminalPaneChromeActions {
        MacTerminalPaneChromeActions(
            hasStatsTab: statsTabManager.hasOpenTab(for: server.id),
            onOpenNewTerminal: {
                openNewTab(selectTerminalViewOnSuccess: true)
            },
            onBrowseRex: tabManager.remoteSessionCoordinator.usesRex(for: server) ? {
                openNewTab(selectTerminalViewOnSuccess: true, browseRex: true)
            } : nil,
            onOpenNewFiles: {
                openNewFileTab(selectFilesViewOnSuccess: true)
            },
            onOpenStats: {
                _ = statsTabManager.openTab(for: server.id)
                tabManager.sessionState.selectView(.stats, for: server.id)
            },
            onOpenSettings: {
                onOpenSettings?()
            },
            onEditServer: {
                serverFormIntent = .edit(server)
            },
            onDuplicateServer: {
                serverFormIntent = .duplicate(server)
            },
            onDisconnect: {
                showingDisconnectConfirmation = true
            },
            onAnimatedClosePane: { tab, paneId in
                macPaneCloseAnimator.animateClose(
                    tab: tab,
                    paneId: paneId,
                    tabManager: tabManager,
                    reduceMotion: accessibilityReduceMotion
                )
            }
        )
    }

    func platformChrome(backgroundColor: Color) -> some View {
        let surfaceBackground = selectedView.backgroundColor(terminalBackground: backgroundColor)
        let showsHeader = selectedView != .terminal || serverTabs.isEmpty
        return ZStack {
            terminalLayer
                .zIndex(selectedView == .terminal ? 1 : 0)

            if showsHeader || selectedFileTab != nil || statsTabManager.hasOpenTab(for: server.id) {
                VStack(spacing: 0) {
                    MacConnectionHeaderBar(
                        server: server,
                        selectedView: selectedView,
                        selectedFileTab: selectedFileTab,
                        isTerminalSurface: selectedView == .terminal,
                        surfaceBackground: surfaceBackground,
                        foregroundColor: headerForegroundColor,
                        fileBrowser: fileBrowser,
                        hasStatsTab: statsTabManager.hasOpenTab(for: server.id),
                        onFilesParent: {
                            guard let tab = selectedFileTab else { return }
                            Task { await fileBrowser.goUp(in: tab, server: server) }
                        },
                        onFilesRefresh: {
                            guard let tab = selectedFileTab else { return }
                            Task { await fileBrowser.refresh(server: server, tab: tab) }
                        },
                        onFilesUpload: {
                            guard let tab = selectedFileTab else { return }
                            fileBrowser.requestUploadPicker(
                                for: tab,
                                destinationPath: fileBrowser.currentPath(for: tab)
                            )
                        },
                        onFilesNewFolder: {
                            guard let tab = selectedFileTab else { return }
                            fileBrowser.requestCreateFolder(
                                for: tab,
                                destinationPath: fileBrowser.currentPath(for: tab)
                            )
                        },
                        onFilesToggleHidden: {
                            guard let tab = selectedFileTab else { return }
                            fileBrowser.setShowHiddenFiles(!fileBrowser.showHiddenFiles(for: tab), for: tab)
                        },
                        onFilesCopyPath: {
                            let path = selectedFileTab.map { fileBrowser.currentPath(for: $0) } ?? "/"
                            Clipboard.copy(path)
                        },
                        onOpenNewTerminal: {
                            openNewTab(selectTerminalViewOnSuccess: true)
                        },
                        onOpenNewFiles: {
                            openNewFileTab(selectFilesViewOnSuccess: true)
                        },
                        onOpenStats: {
                            _ = statsTabManager.openTab(for: server.id)
                            tabManager.sessionState.selectView(.stats, for: server.id)
                        },
                        onOpenSettings: {
                            onOpenSettings?()
                        },
                        onEditServer: {
                            serverFormIntent = .edit(server)
                        },
                        onDuplicateServer: {
                            serverFormIntent = .duplicate(server)
                        },
                        onDisconnect: {
                            showingDisconnectConfirmation = true
                        }
                    )

                    surfaceBackground
                        .overlay {
                            if server.connectionMode.supportsSSHServices, let tab = statsTabManager.tab(for: server.id) {
                                MacTabLayer(isSelected: selectedView == .stats) {
                                    statsLayer(backgroundColor: surfaceBackground)
                                }
                                .id(tab.id)
                            }
                        }
                        .overlay {
                            if server.connectionMode.supportsSSHServices {
                                MacTabLayer(isSelected: selectedView == .files) {
                                    filesLayer
                                }
                                .id(selectedFileTabId)
                            }
                        }
                }
                .opacity(showsHeader ? 1 : 0)
                .allowsHitTesting(showsHeader)
                .accessibilityHidden(!showsHeader)
                .zIndex(showsHeader ? 2 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(surfaceBackground)
        .ignoresSafeArea(.container, edges: .top)
    }

    private func statsLayer(backgroundColor: Color) -> some View {
        ServerStatsView(
            server: server,
            backgroundColor: backgroundColor,
            sharedClientProvider: { tabManager.transportCoordinator.sharedStatsClient(for: server.id) },
            dependencies: statsDependencies,
            isDockerUnlocked: storeManager.allowsProFeatures,
            isActive: selectedView == .stats
        )
    }

    @ViewBuilder
    private var terminalLayer: some View {
        ForEach(serverTabs, id: \.id) { tab in
            let isVisible = selectedView == .terminal && selectedTabId == tab.id
            let voiceRuntime = voiceInputRuntimeStore.runtime(for: tab.id)
            TerminalTabView(
                tab: tab,
                server: server,
                tabManager: tabManager,
                securityActions: terminalSecurityActions,
                isSelected: isVisible,
                isSplitZoomed: terminalContent.state.splitZoomedTabIds.contains(tab.id),
                appearance: terminalAppearanceSnapshot,
                voiceSettingsStore: voiceInputRuntimeStore.settingsStore,
                audioService: voiceRuntime.audioService,
                voiceRecordingOperation: voiceRuntime.recordingOperation,
                macPaneCloseAnimator: macPaneCloseAnimator,
                macPaneChromeActions: macPaneChromeActions
            )
            .onDisappear { macPaneCloseAnimator.finalizePendingClose(for: tab.id) }
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
            .zIndex(isVisible ? 1 : 0)
        }
    }

    func platformHandleSelectedViewChange(_ newValue: ConnectionViewTabID) {}

    func platformPrepareForPaneClose() {}
}
#endif
