import Foundation
import Combine
import os.log

extension TerminalTabManager {
    // MARK: - Tab Management

    func workingDirectoryCandidate(for serverId: UUID) -> String? {
        if let selectedTab = sessionState.selectedTab(for: serverId),
           let directory = sessionState.paneState(for: selectedTab.focusedPaneId)?.workingDirectory {
            return directory
        }
        return sessionState.firstPaneState(for: serverId)?.workingDirectory
    }

    /// Open a new tab for a server
    @discardableResult
    func openTab(for server: Server, browseRex: Bool = false) async throws -> TerminalTab {
        if tabOpenAttemptsByServer[server.id] != nil {
            throw TerminalTabOpeningError.alreadyOpening
        }
        // Avoid prompting for a tab we cannot open. Access can change during unlock.
        try dependencies.effects.validateTabAccess(server, sessionState)
        let attemptID = UUID()
        tabOpenAttemptsByServer[server.id] = attemptID
        defer {
            if tabOpenAttemptsByServer[server.id] == attemptID {
                tabOpenAttemptsByServer[server.id] = nil
            }
        }

        let isAuthorized = await dependencies.effects.authorizeServer(server)
        try Task.checkCancellation()
        guard tabOpenAttemptsByServer[server.id] == attemptID else {
            throw CancellationError()
        }
        guard isAuthorized else {
            throw VVTermError.authenticationFailed
        }

        try dependencies.effects.validateTabAccess(server, sessionState)
        if sessionState.tabs(for: server.id).isEmpty {
            dependencies.effects.prepareInitialConnection(server)
        }

        let sourcePaneId = sessionState.selectedTab(for: server.id)?.focusedPaneId
        let sourceWorkingDirectory = sourcePaneId
            .flatMap { sessionState.paneState(for: $0)?.workingDirectory }
        let tab = sessionState.createTab(
            serverId: server.id,
            title: server.name,
            sourcePaneId: sourcePaneId,
            sourceWorkingDirectory: sourceWorkingDirectory,
            remoteSessionStatus: remoteSessionCoordinator.isEnabled(for: server.id) ? .unknown : .off
        )

        if browseRex {
            sessionState.updatePane(tab.rootPaneId) { $0.requestsRexPicker = true }
        }
        logger.info("Opened new tab for \(server.name), pane: \(tab.rootPaneId)")
        return tab
    }

    /// Close a tab
    func closeTab(_ tab: TerminalTab) {
        closeTab(tab, intent: .explicitClose)
    }

    func closeTab(
        _ tab: TerminalTab,
        intent: TerminalTeardownIntent
    ) {
        guard let currentTab = sessionState.tab(id: tab.id, for: tab.serverId) else {
            logger.warning("closeTab: tab not found \(tab.id.uuidString, privacy: .public)")
            return
        }

        presentationState.removeTab(currentTab.id)

        // Clean up all panes in this tab
        for paneId in currentTab.allPaneIds {
            cleanupPane(paneId, intent: intent)
        }

        sessionState.removeTab(currentTab)

        dependencies.effects.noteTerminalSessionEnded(hasConnectedPanes)

        logger.info("Closed tab \(currentTab.id)")
    }

    /// Close all tabs for a server
    func closeAllTabs(for serverId: UUID) {
        tabOpenAttemptsByServer[serverId] = nil
        closeAllTabs(for: serverId, intent: .explicitClose)
    }

    private func closeAllTabs(
        for serverId: UUID,
        intent: TerminalTeardownIntent
    ) {
        let serverTabs = sessionState.tabs(for: serverId)
        for tab in serverTabs {
            closeTab(tab, intent: intent)
        }
    }

    /// Disconnect all terminal tabs for a specific server.
    func disconnectServer(_ serverId: UUID) {
        tabOpenAttemptsByServer[serverId] = nil
        closeAllTabs(for: serverId, intent: .explicitServerDisconnect)
        sessionState.removeServer(serverId)
        sessionState.selectView(nil, for: serverId)
        sessionState.persistNow()
        logger.info("Disconnected all terminal tabs for server \(serverId.uuidString, privacy: .public)")
    }

    /// Disconnect every active terminal tab.
    func disconnectAll() {
        tabOpenAttemptsByServer.removeAll()
        for serverId in sessionState.serverIdsWithTabs {
            disconnectServer(serverId)
        }
        sessionState.persistNow()
        logger.info("Disconnected all terminal tabs")
    }

    /// Flushes reconnectable state and releases local runtime resources without
    /// deleting tabs or terminating remote resumable sessions.
    @discardableResult
    func beginApplicationTermination() -> Task<Void, Never> {
        let paneIds = sessionState.prepareForApplicationTermination()
            .union(transportCoordinator.ownedPaneIds)
        reconnectCoordinator.prepareForApplicationTermination()
        tabOpenAttemptsByServer.removeAll()
        for paneId in paneIds {
            detachTerminalRegistration(for: paneId)
        }
        richPasteRuntimeStore.removeAll()
        titleStore.removeAllRuntimeTitles()

        logger.info("Preserved terminal tabs while releasing application runtime state")
        return transportCoordinator.beginApplicationTermination(paneIds: paneIds)
    }

    func reconnectPaneFacts(for paneId: UUID) -> TerminalReconnectPaneFacts? {
        sessionState.paneState(for: paneId).map {
            TerminalReconnectPaneFacts(
                connectionState: $0.connectionState,
                hasEstablishedConnection: $0.hasEstablishedConnection
            )
        }
    }

    #if os(macOS)
    var offlineMacRecoveryPaneIDs: [UUID] {
        sessionState.allPaneStates.compactMap { paneState in
            MacTerminalRecoveryPolicy.shouldPrepareWhileOffline(
                connectionState: paneState.connectionState,
                hasEstablishedConnection: paneState.hasEstablishedConnection
            ) ? paneState.paneId : nil
        }
    }

    var macRecoveryCandidates: [MacTerminalRecoveryCandidate] {
        sessionState.allPaneStates.compactMap { paneState in
            let strategy = MacTerminalRecoveryPolicy.readyStrategy(
                connectionState: paneState.connectionState,
                hasEstablishedConnection: paneState.hasEstablishedConnection,
                activeTransport: paneState.activeTransport,
                hasEternalTerminalRuntime: transportCoordinator.hasEternalTerminalRuntime(for: paneState.paneId)
            )
            return strategy == .ignore
                ? nil
                : MacTerminalRecoveryCandidate(paneId: paneState.paneId, strategy: strategy)
        }
    }

    func markMoshConnectedAfterRecoveryIfNeeded(for paneId: UUID) {
        guard sessionState.paneState(for: paneId)?.activeTransport == .mosh,
              sessionState.paneState(for: paneId)?.connectionState.isConnected != true else {
            return
        }
        updatePaneState(paneId, connectionState: .connected)
    }
    #endif

    func startReconnectConnection(_ paneId: UUID) -> Bool {
        guard let paneState = sessionState.paneState(for: paneId) else { return false }
        updatePaneState(
            paneId,
            connectionState: TerminalConnectionAttemptPolicy.state(
                attempt: 1,
                hasEstablishedConnection: paneState.hasEstablishedConnection
            )
        )
        return true
    }

    func failReconnect(_ paneId: UUID) {
        guard sessionState.containsPane(paneId) else { return }
        logger.error("Reconnect deadline exceeded for pane \(paneId.uuidString, privacy: .public)")
        if sessionState.paneState(for: paneId)?.disconnectReason != nil {
            sessionState.updatePane(paneId, persist: true) {
                $0.disconnectReason = nil
            }
        }
        updatePaneState(
            paneId,
            connectionState: .failed(.reconnectTimedOut)
        )
    }

    func logReconnectEvent(_ event: TerminalReconnectCoordinator.Event) {
        logger.info(
            "Reconnect stage=\(event.stage.rawValue, privacy: .public) monotonic=\(event.systemUptime, privacy: .public) pane=\(event.attempt.paneId.uuidString, privacy: .public) attempt=\(event.attempt.id.uuidString, privacy: .public) generation=\(event.attempt.generation.uuidString, privacy: .public)"
        )
    }

    func clearMoshFallbackDiagnostics(for paneId: UUID) {
        sessionState.updatePane(paneId) { $0.transportState.clearFallbackDiagnostics() }
    }
}
