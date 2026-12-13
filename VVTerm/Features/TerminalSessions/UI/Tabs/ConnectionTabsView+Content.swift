import SwiftUI

extension ConnectionTerminalContainer {
    var sharedBody: some View {
        let backgroundColor = liveTerminalBackgroundColor

        return platformChrome(backgroundColor: backgroundColor)
            .onAppear {
                voiceInputRuntimeStore.synchronize(
                    tabIDs: Set(serverTabs.map(\.id)),
                    for: server.id
                )
                repairSelectedTabSelectionIfNeeded()
                platformHandleSelectedViewChange(selectedView)
                ensureInitialFileTabIfNeeded()
            }
            .task(id: terminalAppearanceSnapshot) {
                let snapshot = terminalThemeManager.activateAppearance(terminalAppearance)
                ghosttyApp.applyAppearance(snapshot)
            }
            .onChange(of: selectedView) { newValue in
                platformHandleSelectedViewChange(newValue)
                ensureInitialFileTabIfNeeded()
            }
            .onChange(of: serverTabs.map(\.id)) { tabIDs in
                voiceInputRuntimeStore.synchronize(
                    tabIDs: Set(tabIDs),
                    for: server.id
                )
                repairSelectedTabSelectionIfNeeded()
            }
            #if os(iOS)
            .onChange(of: isZenModeEnabled) { newValue in
                if !newValue {
                    showingZenPanel = false
                }
                if newValue {
                    isFloatingControlShownInZen = true
                }
            }
            #endif
            .onDisappear {
                statsDependencies.runtimeStore.releaseCollector(for: server.id)
            }
            .limitReachedAlert(.tabs, isPresented: $showingTabLimitAlert)
            .limitReachedAlert(.fileTabs, isPresented: $showingFileTabLimitAlert)
            .splitPaneProFeatureAlert(isPresented: $showingSplitPaneUpgradeAlert)
    }

    @ViewBuilder
    var filesLayer: some View {
        if let selectedFileTab {
            RemoteFileBrowserScreen(
                browser: fileBrowser,
                server: server,
                fileTab: selectedFileTab,
                initialPath: selectedFileTab.seedPath,
                isActive: selectedView == .files,
                connectionActions: {
                    #if os(iOS)
                    TerminalSessionMenuActions(
                        style: .menu, isTerminalSelected: false, zenMode: .unavailable,
                        composer: nil, canOpenSessions: canOpenSessions, canDisconnect: true,
                        perform: { onSessionCommand?($0) }
                    )
                    #else
                    EmptyView()
                    #endif
                }
            ) { currentPath in
                fileTabManager.updateLastKnownPath(currentPath, for: selectedFileTab.id)
            }
            .id(selectedFileTab.id)
            .zIndex(1)
        } else {
            RemoteFileTabsEmptyState(server: server) {
                openNewFileTab(selectFilesViewOnSuccess: false)
            }
            .zIndex(1)
        }
    }

    @ViewBuilder
    var body: some View {
        platformBody
            .environment(\.openRemoteTerminalFile, openRemoteFileLink)
            .sheet(item: remoteSessionAttachPromptBinding) { prompt in
                RemoteSessionAttachPromptSheet(
                    prompt: prompt,
                    onConfirm: { selection in
                        tabManager.remoteSessionCoordinator.resolvePrompt(
                            requestID: prompt.id,
                            selection: selection
                        )
                    }
                )
                .adaptiveSoftScrollEdges()
            }
    }

    func handleNewTabCommand() {
        if selectedView == .files {
            openNewFileTab(selectFilesViewOnSuccess: true)
        } else {
            openNewTab(selectTerminalViewOnSuccess: true)
        }
    }

    private func ensureInitialFileTabIfNeeded() {
        #if os(iOS)
        guard selectedView == .files else { return }

        let seedPath = selectedTab.flatMap {
            tabManager.sessionState.paneState(for: $0.focusedPaneId)?.workingDirectory
        }
        DispatchQueue.main.async {
            guard selectedView == .files else { return }
            guard let fileTab = fileTabManager.ensureInitialTab(
                for: server,
                seedPath: seedPath,
                hasProAccess: storeManager.allowsProFeatures
            ) else { return }
            fileBrowser.prepareNewTab(fileTab, duplicating: nil)
        }
        #endif
    }

    private func repairSelectedTabSelectionIfNeeded() {
        let currentId = tabManager.sessionState.selectedTabId(for: server.id)
        let repairedId = selectedTabId
        guard currentId != repairedId else { return }
        tabManager.sessionState.selectTab(repairedId, for: server.id)
    }

    func openNewTab(selectTerminalViewOnSuccess: Bool = false, browseRex: Bool = false) {
        #if os(iOS)
        guard availableTabs.visibleTabs.contains(.terminal) else { return }
        #endif
        Task {
            do {
                let tab = try await tabManager.openTab(for: server, browseRex: browseRex)
                await MainActor.run {
                    if selectTerminalViewOnSuccess {
                        #if os(macOS)
                        tabManager.sessionState.selectView(.terminal, for: server.id)
                        #else
                        tabManager.sessionState.selectView(
                            availableTabs.effectiveView(for: .terminal),
                            for: server.id
                        )
                        #endif
                    }
                    selectedTabIdBinding.wrappedValue = tab.id
                }
            } catch SessionListActions.OpenError.tabLimit {
                showingTabLimitAlert = true
            } catch {
                // No-op: user cancelled biometric auth or open failed.
            }
        }
    }

    private func openRemoteFileLink(_ url: URL) -> Bool {
        guard server.connectionMode.supportsSSHServices, let url = TerminalLinkPolicy.destination(url.absoluteString), url.isFileURL else { return false }
        guard let tab = fileTabManager.openTab(
            for: server,
            seedPath: nil,
            hasProAccess: storeManager.allowsProFeatures
        ) else {
            showingFileTabLimitAlert = true
            return true
        }
        fileBrowser.prepareNewTab(tab, duplicating: nil)
        fileBrowser.openLinkedPath(url.path, in: tab, server: server)
        viewTabConfig.setVisibility(for: .files, isVisible: true)
        tabManager.sessionState.selectView(.files, for: server.id)
        return true
    }

    func openNewFileTab(selectFilesViewOnSuccess: Bool = false) {
        guard server.connectionMode.supportsSSHServices else { return }
        guard fileTabManager.canOpenNewTab(
            for: server.id,
            hasProAccess: storeManager.allowsProFeatures
        ) else {
            showingFileTabLimitAlert = true
            return
        }

        let sourceTab = selectedFileTab
        let seedPath = sourceTab.flatMap { fileBrowser.lastVisitedPath(for: $0) }
            ?? selectedTab.flatMap {
                tabManager.sessionState.paneState(for: $0.focusedPaneId)?.workingDirectory
            }
        let newTab = sourceTab.flatMap {
            fileTabManager.duplicateTab(
                $0,
                seedPath: seedPath,
                hasProAccess: storeManager.allowsProFeatures
            )
        } ?? fileTabManager.openTab(
            for: server,
            seedPath: seedPath,
            hasProAccess: storeManager.allowsProFeatures
        )

        guard let newTab else { return }
        fileBrowser.prepareNewTab(newTab, duplicating: sourceTab)

        if selectFilesViewOnSuccess {
            #if os(macOS)
            tabManager.sessionState.selectView(.files, for: server.id)
            #else
            tabManager.sessionState.selectView(
                availableTabs.effectiveView(for: .files),
                for: server.id
            )
            #endif
        }
    }

    func selectPreviousTab() {
        guard let currentId = selectedTabId,
              let currentIndex = serverTabs.firstIndex(where: { $0.id == currentId }),
              currentIndex > 0 else { return }
        selectedTabIdBinding.wrappedValue = serverTabs[currentIndex - 1].id
    }

    func selectNextTab() {
        guard let currentId = selectedTabId,
              let currentIndex = serverTabs.firstIndex(where: { $0.id == currentId }),
              currentIndex < serverTabs.count - 1 else { return }
        selectedTabIdBinding.wrappedValue = serverTabs[currentIndex + 1].id
    }

    func selectPreviousFileTab() {
        fileTabManager.selectPreviousTab(for: server.id)
    }

    func selectNextFileTab() {
        fileTabManager.selectNextTab(for: server.id)
    }

    private func baseFileTabTitle(for tab: RemoteFileTab) -> String {
        let candidatePath = fileBrowser.lastVisitedPath(for: tab)
            ?? tab.lastKnownPath
            ?? tab.seedPath

        guard let candidatePath else {
            return server.name.nonEmptyString ?? "/"
        }

        let normalizedPath = RemoteFilePath.normalize(candidatePath)
        guard normalizedPath != "/" else {
            return server.name.nonEmptyString ?? "/"
        }

        return RemoteFilePath.breadcrumbs(for: normalizedPath).last?.title ?? (server.name.nonEmptyString ?? "/")
    }

    func displayedFileTabTitle(for tab: RemoteFileTab) -> String {
        let baseTitles = Dictionary(
            uniqueKeysWithValues: serverFileTabs.map { ($0.id, baseFileTabTitle(for: $0)) }
        )
        let titleCounts = Dictionary(grouping: baseTitles.values, by: { $0 }).mapValues(\.count)
        var seenCounts: [String: Int] = [:]
        var resolvedTitles: [UUID: String] = [:]

        for tab in serverFileTabs {
            let baseTitle = baseTitles[tab.id] ?? (server.name.nonEmptyString ?? "/")
            guard (titleCounts[baseTitle] ?? 0) > 1 else {
                resolvedTitles[tab.id] = baseTitle
                continue
            }

            seenCounts[baseTitle, default: 0] += 1
            resolvedTitles[tab.id] = "\(baseTitle) (\(seenCounts[baseTitle, default: 0]))"
        }

        return resolvedTitles[tab.id] ?? baseFileTabTitle(for: tab)
    }
}
