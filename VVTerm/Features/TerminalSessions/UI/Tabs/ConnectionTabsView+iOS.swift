#if os(iOS)
import SwiftUI

private struct TerminalKeyboardSafeAreaHost<Content: View>: View {
    let isTerminalSelected: Bool
    let content: Content

    init(
        isTerminalSelected: Bool,
        @ViewBuilder content: () -> Content
    ) {
        self.isTerminalSelected = isTerminalSelected
        self.content = content()
    }

    var body: some View {
        content.modifier(
            TerminalKeyboardSafeAreaModifier(
                isEnabled: isTerminalSelected
            )
        )
    }
}

extension ConnectionTerminalContainer {
    var platformBody: some View {
        sharedBody
            .alert(
                disconnectAlertTitle,
                isPresented: $showingDisconnectConfirmation,
            ) {
                Button("Cancel", role: .cancel) {}
                Button(disconnectActionTitle, role: .destructive) {
                    disconnectFromServer()
                }
            } message: {
                Text(disconnectAlertMessage)
            }
            .terminalCloseConfirmationAlert(
                isPresented: $showingPaneCloseConfirmation,
                message: String(localized: "The SSH connection will be terminated."),
                onClose: closeFocusedPaneConfirmed
            )
            .sheet(item: $serverFormIntent) { intent in
                NavigationStack {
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
                }
                .adaptiveSoftScrollEdges()
            }
    }

    func platformChrome(backgroundColor: Color) -> some View {
        TerminalKeyboardSafeAreaHost(isTerminalSelected: selectedView == .terminal) {
            VStack(spacing: 0) {
                if !isZenModeEnabled {
                    headerTabsBar
                }

                platformContentStack(backgroundColor: backgroundColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(backgroundColor)
            }
            .overlay {
                platformFloatingInputOverlay
                    .zIndex(10)
            }
            .background(backgroundColor.ignoresSafeArea(.all))
        }
    }

    @ViewBuilder
    private func platformContentStack(backgroundColor: Color) -> some View {
        Group {
            switch selectedView {
            case .stats:
                statsLayer(backgroundColor: backgroundColor)
            case .files:
                filesLayer
            case .terminal:
                terminalLayer(backgroundColor: backgroundColor)
            }
        }
        // View switches must swap content without implicit animations: animating
        // the insertion of the Metal-backed terminal view during the segmented
        // picker's transition hangs the main thread in a trait-update loop.
        .transaction { transaction in
            transaction.animation = nil
        }
    }

    @ViewBuilder
    private func statsLayer(backgroundColor: Color) -> some View {
        // Mount stats only while selected. The dashboard nests ViewThatFits,
        // Grid, and lazy stacks; keeping it in the hierarchy at opacity 0 makes
        // every layout pass of the other views re-measure it, which explodes
        // combinatorially and hangs the main thread when the terminal mounts.
        if selectedView == .stats {
            ServerStatsView(
                server: server,
                backgroundColor: backgroundColor,
                sharedClientProvider: { tabManager.transportCoordinator.sharedStatsClient(for: server.id) },
                dependencies: statsDependencies,
                isDockerUnlocked: storeManager.allowsProFeatures,
                isActive: scenePhase == .active
            )
            .zIndex(1)
        }
    }

    private func terminalLayer(backgroundColor: Color) -> some View {
        ZStack {
            ForEach(serverTabs.filter { tab in
                tab.id == selectedTabId || tab.allPaneIds.contains {
                    tabManager.terminalSurfaceStore.surface(for: $0) != nil
                }
            }) { tab in
                let selected = tab.id == selectedTabId
                let voiceRuntime = voiceInputRuntimeStore.runtime(for: tab.id)
                TerminalTabView(
                    tab: tab,
                    server: server,
                    tabManager: tabManager,
                    securityActions: terminalSecurityActions,
                    isSelected: selected,
                    isSplitZoomed: terminalContent.state.splitZoomedTabIds.contains(tab.id),
                    appearance: terminalAppearanceSnapshot,
                    voiceSettingsStore: voiceInputRuntimeStore.settingsStore,
                    audioService: voiceRuntime.audioService,
                    voiceRecordingOperation: voiceRuntime.recordingOperation
                )
                // Retain visited tab UI and input views. Unvisited tabs stay lazy.
                .id(tab.id)
                // The opaque selected tab covers inactive tabs. Do not disable their
                // hit testing here: UIKit would resign before the coordinator transfers focus.
                .background(backgroundColor)
                .zIndex(selected ? 1 : 0)
                .accessibilityHidden(!selected)
            }
            if serverTabs.isEmpty {
                TerminalEmptyStateView(server: server) { openNewTab() }
            }
        }
        .terminalKeyboardAvoidance(
            focusedPaneId: selectedTab?.focusedPaneId,
            paneIds: selectedTab?.allPaneIds ?? [],
            terminalSurfaceChange: tabManager.terminalSurfaceStore.latestChange,
            terminalProvider: { tabManager.terminalSurfaceStore.ghosttySurface(for: $0) },
            keyboardCoordinator: tabManager.keyboardCoordinator,
            scope: .container
        )
    }

    @ViewBuilder
    private var headerTabsBar: some View {
        if selectedView == .terminal && serverTabs.count > 1 {
            NavigationBarAlignedContainer {
                SharedTerminalTabsBar(
                    tabs: serverTabs,
                    selectedTabId: selectedTabIdBinding,
                    projection: terminalToolbarProjection.tabStrip,
                    onClose: { tabManager.closeTab($0) }
                )
            }
            .frame(height: ServerViewTopTabBarMetrics.barHeight)
            .padding(.vertical, 6)
        }

        if selectedView == .files && serverFileTabs.count > 1 {
            RemoteFileTabsBar(
                tabs: serverFileTabs,
                selectedTabId: selectedFileTabIdBinding,
                titleForTab: displayedFileTabTitle(for:),
                onSelect: { fileTabManager.selectTab($0) },
                onClose: { tab in
                    if let removedTab = fileTabManager.closeTab(tab) {
                        fileBrowser.removeState(for: removedTab.id)
                    }
                }
            )
        }
    }

    private func disconnectFromServer() {
        statsDependencies.runtimeStore.releaseCollector(for: server.id)
        tabManager.disconnectServer(server.id)
        fileBrowser.disconnect(serverId: server.id)
        fileTabManager.disconnect(serverId: server.id)
    }

    func platformHandleSelectedViewChange(_ selectedView: ConnectionViewTabID) {
        guard selectedView != .terminal else { return }
        for tab in serverTabs {
            for paneId in tab.allPaneIds {
                tabManager.presentationState.applyVoiceEvent(.pendingReturnDismissed, for: paneId)
            }
        }
    }

    func platformPrepareForPaneClose() {
        tabManager.keyboardCoordinator.deactivateInputImmediately(reason: .routeModal)
    }

    @ViewBuilder
    private var platformFloatingInputOverlay: some View {
        ZStack {
            if let tab = selectedTab {
                let runtime = voiceInputRuntimeStore.runtime(for: tab.id)
                TerminalFloatingInputOverlay(
                    selectedView: selectedView,
                    isZenModeEnabled: isZenModeEnabled,
                    isFloatingControlShownInZen: isFloatingControlShownInZen,
                    hasProAccess: storeManager.allowsProFeatures,
                    terminalIsReady: focusedTerminalCanAcceptInput,
                    floatingControls: terminalToolbarProjection.floatingControls,
                    keyboardCoordinator: tabManager.keyboardCoordinator,
                    preferencesStore: floatingControlPreferencesStore,
                    voiceSettingsStore: voiceInputRuntimeStore.settingsStore,
                    audioService: runtime.audioService,
                    voiceRecordingOperation: runtime.recordingOperation,
                    onVoiceToggle: triggerVoiceInput,
                    onCancelVoice: runtime.cancel,
                    onShowKeyboard: showKeyboardForFocusedTerminal,
                    onSendReturn: sendReturnForFocusedTerminal,
                    onSystemAction: performSystemAction
                )
            }

            if isZenModeEnabled {
                zenModeOverlay
                    .zIndex(1)
            }
        }
        .transition(.opacity)
    }

    private var zenModeOverlay: some View {
        ZenModeFloatingOverlay(isPanelPresented: $showingZenPanel) { panelWidth in
            IOSZenModePanel(
                width: panelWidth,
                server: server,
                selectedView: selectedView,
                selectedViewBinding: selectedViewBinding,
                viewTabs: visibleViewTabs,
                terminalTabs: serverTabs,
                selectedTerminalTabId: selectedTabIdBinding,
                terminalTabTitle: { tabManager.titleStore.displayTitle(for: $0) },
                paneState: { tabManager.sessionState.paneState(for: $0.focusedPaneId) },
                onCloseTerminalTab: { tabManager.closeTab($0) },
                fileTabs: serverFileTabs,
                selectedFileTabId: selectedFileTabIdBinding,
                fileTabTitle: displayedFileTabTitle(for:),
                onSelectFileTab: { fileTabManager.selectTab($0) },
                onCloseFileTab: { tab in
                    if let removedTab = fileTabManager.closeTab(tab) {
                        fileBrowser.removeState(for: removedTab.id)
                    }
                },
                floatingControlCanBeShown: canShowConfiguredFloatingControl,
                floatingControlIsShown: $isFloatingControlShownInZen,
                onNewTerminalTab: {
                    showingZenPanel = false
                    openNewTab(selectTerminalViewOnSuccess: true)
                },
                onNewFileTab: {
                    showingZenPanel = false
                    openNewFileTab(selectFilesViewOnSuccess: true)
                },
                sessionActions: TerminalSessionMenuActions(
                    style: .zen,
                    isTerminalSelected: selectedView == .terminal,
                    zenMode: .active,
                    composer: selectedTab.map {
                        tabManager.richPasteRuntimeStore.runtime(for: $0.focusedPaneId, tabManager: tabManager).composer
                    },
                    canOpenSessions: canOpenSessions,
                    canDisconnect: true,
                    perform: { command in
                        showingZenPanel = false
                        onSessionCommand?(command)
                    }
                ),
                onBack: {
                    showingZenPanel = false
                    onLeaveRoute?()
                }
            )
        }
    }

    private var focusedTerminal: GhosttyTerminalView? {
        guard let paneID = terminalToolbarProjection.floatingControls.state.focusedPaneId else {
            return nil
        }
        return tabManager.terminalSurfaceStore.ghosttySurface(for: paneID)
    }

    private var canShowConfiguredFloatingControl: Bool {
        floatingControlPreferencesStore.preferences.activeStyle(
            hasProAccess: storeManager.allowsProFeatures
        ) != nil
    }

    private var focusedTerminalCanAcceptInput: Bool {
        guard let paneID = terminalToolbarProjection.floatingControls.state.focusedPaneId,
              tabManager.sessionState.paneState(for: paneID)?.connectionState.isConnected == true else {
            return false
        }
        return focusedTerminal?.canRouteTerminalInput == true
    }

    private func triggerVoiceInput() {
        guard let tab = selectedTab else { return }
        let voiceIsActive = voiceInputRuntimeStore.runtime(for: tab.id)
            .recordingOperation.isActive
        guard voiceIsActive
                || (voiceInputRuntimeStore.settingsStore.settings.terminalVoiceButtonEnabled
                    && focusedTerminalCanAcceptInput) else { return }
        _ = focusedTerminal?.triggerVoiceInput()
    }

    private func showKeyboardForFocusedTerminal() {
        guard selectedView == .terminal,
              terminalToolbarProjection.floatingControls.state.focusedPaneId != nil else {
            return
        }
        clearPendingVoiceReturn()
        tabManager.keyboardCoordinator.userRequestedShow()
        focusedTerminal?.dismissFindNavigator()
    }

    private func sendReturnForFocusedTerminal() {
        guard focusedTerminal?.sendReturnKey() == true else { return }
        clearPendingVoiceReturn()
    }

    private func performSystemAction(_ action: TerminalAccessorySystemActionID) {
        guard focusedTerminal?.performAccessorySystemAction(action) == true else { return }
        guard let paneID = terminalToolbarProjection.floatingControls.state.focusedPaneId else {
            return
        }
        tabManager.presentationState.applyVoiceEvent(.systemActionSent(action), for: paneID)
    }

    private func clearPendingVoiceReturn() {
        guard let paneID = terminalToolbarProjection.floatingControls.state.focusedPaneId else {
            return
        }
        tabManager.presentationState.applyVoiceEvent(.pendingReturnDismissed, for: paneID)
    }

    private var disconnectAlertTitle: String {
        String(localized: "Close Tab?")
    }

    private var disconnectActionTitle: String {
        String(localized: "Close")
    }

    private var disconnectAlertMessage: String {
        let terminalCount = serverTabs.count
        let fileCount = serverFileTabs.count

        if terminalCount == 0, fileCount == 0 {
            return String(localized: "This will return to the server list.")
        }

        if terminalCount > 0, fileCount > 0 {
            return String(localized: "All terminal and file tabs for this server will be closed.")
        }

        if fileCount > 0 {
            return String(localized: "All file tabs for this server will be closed.")
        }

        return String(localized: "All terminal tabs for this server will be closed.")
    }
}
#endif
