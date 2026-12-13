import Foundation
import os.log

extension TerminalTransportCoordinator {
    func beginShellStart(
        for paneId: UUID,
        client: SSHClient
    ) -> SSHShellRegistry.StartToken? {
        guard let serverId = sessionAccess.paneState(paneId)?.serverId else { return nil }
        let result = registry.beginShellStart(
            for: paneId,
            serverId: serverId,
            client: client
        )
        handleStaleShellStartContext(
            result.staleContext,
            logMessage: "Recovered stale pane shell-start lock for",
            paneId: paneId
        )
        return result.token
    }

    func finishShellStart(
        for paneId: UUID,
        client: SSHClient,
        startToken: SSHShellRegistry.StartToken
    ) {
        registry.finishShellStart(
            for: paneId,
            client: client,
            startToken: startToken
        )
    }

    func handleStaleShellStartContext(
        _ staleContext: SSHShellRegistry.StartContext?,
        logMessage: StaticString,
        paneId: UUID
    ) {
        guard let staleContext else { return }
        logger.warning("\(logMessage) \(paneId.uuidString, privacy: .public)")
        remoteSessionCoordinator.cancelPrompt(requestID: staleContext.token.id)
        if !registry.hasClientReferences(staleContext.client) {
            let registry = registry
            Task { @MainActor [weak registry] in
                guard let registry else { return }
                await registry.performTrackedCleanup(for: staleContext.client) { [weak registry] in
                    guard registry?.hasClientReferences(staleContext.client) == false else { return }
                    await staleContext.client.disconnect()
                }
            }
        }
    }

    func unregisterSSHClient(
        for paneId: UUID,
        killingManagedRemoteSession identifier: RemoteSessionIdentifier?,
        beforeCleanup: (@MainActor @Sendable () async -> Void)?
    ) async {
        let ownership = detachSSHOwnership(for: paneId)
        if sessionAccess.containsPane(paneId), !registry.hasLiveTransport(for: paneId) {
            sessionAccess.send(.activeTransport(paneId, .ssh))
        }
        await Self.cleanupSSHOwnership(
            ownership,
            registry: registry,
            remoteSessionCoordinator: remoteSessionCoordinator,
            killingManagedRemoteSession: identifier,
            beforeCleanup: beforeCleanup
        )
    }

    func performTrackedConnectionCleanup(
        for client: SSHClient,
        operation: @MainActor @Sendable @escaping () async -> Void
    ) async {
        await registry.performTrackedCleanup(for: client, operation: operation)
    }

    func detachSSHOwnership(for paneId: UUID) -> SSHOwnership {
        registry.cancelConnectionTask(for: paneId)
        lifetime.cancelQueuedIO(for: paneId)
        let ownership = registry.unregisterShell(for: paneId)
        if let pendingStart = ownership.pendingStart {
            remoteSessionCoordinator.cancelPrompt(requestID: pendingStart.token.id)
        }
        return ownership
    }

    static func cleanupSSHOwnership(
        _ ownership: SSHOwnership,
        registry: TerminalTransportRegistry<EternalTerminalRuntime>,
        remoteSessionCoordinator: TerminalRemoteSessionCoordinator,
        killingManagedRemoteSession identifier: RemoteSessionIdentifier?,
        beforeCleanup: (@MainActor @Sendable () async -> Void)?
    ) async {
        guard let registration = ownership.registration else {
            if let pendingStart = ownership.pendingStart,
               !registry.hasClientReferences(pendingStart.client) {
                await registry.performTrackedCleanup(for: pendingStart.client) {
                    if let beforeCleanup { await beforeCleanup() }
                    guard !registry.hasClientReferences(pendingStart.client) else { return }
                    await pendingStart.client.disconnect()
                }
            }
            return
        }

        await registry.performTrackedCleanup(for: registration.client) {
            if let beforeCleanup { await beforeCleanup() }
            if let identifier {
                await remoteSessionCoordinator.killSession(identifier, using: registration.client)
            }
            if !registry.hasClientReferences(registration.client) {
                await registration.client.disconnect()
            } else {
                await registration.client.closeShell(registration.shellId)
            }
        }
    }

    func preferredSSHClient(
        for serverId: UUID,
        allowPendingStart: Bool
    ) -> SSHClient? {
        if let selectedTab = sessionAccess.selectedTab(serverId) {
            let paneIds = [selectedTab.focusedPaneId, selectedTab.rootPaneId] + selectedTab.allPaneIds
            for paneId in paneIds {
                if let client = registry.registeredClient(for: paneId) {
                    return client
                }
            }
        }
        for tab in sessionAccess.tabs(serverId) {
            for paneId in tab.allPaneIds {
                if let client = registry.registeredClient(for: paneId) {
                    return client
                }
            }
        }
        if let client = registry.firstRegisteredClient(for: serverId) {
            return client
        }
        return allowPendingStart ? registry.firstPendingClient(for: serverId) : nil
    }

    func selectedTransport(for serverId: UUID) -> ShellTransport {
        if let selectedTab = sessionAccess.selectedTab(serverId),
           let state = sessionAccess.paneState(selectedTab.focusedPaneId) {
            return state.activeTransport
        }
        if let connectedPane = sessionAccess.allPaneStates().first(where: {
            $0.serverId == serverId && $0.connectionState.isConnected
        }) {
            return connectedPane.activeTransport
        }
        return sessionAccess.allPaneStates().first(where: { $0.serverId == serverId })?.activeTransport ?? .ssh
    }

    func activeMoshRoutes() -> [(paneId: UUID, client: SSHClient, shellId: UUID)] {
        sessionAccess.allPaneStates().compactMap { state in
            guard state.activeTransport == .mosh,
                  let route = registry.shellRoute(for: state.paneId) else { return nil }
            return (state.paneId, route.client, route.shellId)
        }
    }

    func markEternalTerminalTransport(for paneId: UUID) {
        sessionAccess.send(.activeTransport(paneId, .eternalTerminal))
    }

    func deleteResumableState(for paneId: UUID) {
        do {
            try eternalTerminalResumeStore.deleteResumeState(for: paneId)
        } catch {
            logger.error("Failed to delete ET resume credentials: \(error.localizedDescription, privacy: .public)")
        }
        do {
            try moshRecovery.deleteCheckpoint(for: paneId)
        } catch {
            logger.error("Failed to delete Mosh recovery snapshot: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func makeSSHConnectionContext(
        taskId: UUID,
        startToken: SSHShellRegistry.StartToken,
        paneId: UUID,
        server: Server,
        client: SSHClient,
        registry: TerminalTransportRegistry<EternalTerminalRuntime>?,
        sessionAccess: TerminalTransportSessionAccess,
        remoteSessionCoordinator: TerminalRemoteSessionCoordinator?,
        moshRecovery: any TerminalMoshRecoveryServicing
    ) -> TerminalSSHConnectionContext? {
        guard let registry else { return nil }
        let ownsConnection: @MainActor @Sendable () -> Bool = { [weak registry] in
            guard let registry else { return false }
            return registry.isCurrentConnectionTask(taskId: taskId, for: paneId)
                && sessionAccess.containsPane(paneId)
                && registry.ownsConnection(
                    client: client,
                    startToken: startToken,
                    for: paneId
                )
        }
        return TerminalSSHConnectionContext(
            isCurrent: ownsConnection,
            updateConnectionState: { state in
                guard ownsConnection() else { return }
                sessionAccess.send(.connectionState(paneId, state))
            },
            startupPlan: { [weak remoteSessionCoordinator] in
                guard ownsConnection() else { throw CancellationError() }
                guard let remoteSessionCoordinator else { throw CancellationError() }
                if remoteSessionCoordinator.usesRex(for: server) {
                    return try await remoteSessionCoordinator.rexStartupPlan(
                        paneID: paneId, server: server, client: client,
                        requestID: startToken.id, isCurrent: ownsConnection
                    )
                }
                return try await remoteSessionCoordinator.startupPlan(
                    for: paneId,
                    serverID: server.id,
                    client: client,
                    startToken: startToken
                )
            },
            restoreMoshShell: { cols, rows in
                guard ownsConnection(), server.connectionMode == .mosh else { return nil }
                guard let shell = await moshRecovery.restoreShell(
                    for: paneId,
                    using: client,
                    cols: cols,
                    rows: rows
                ) else { return nil }
                let paneState = sessionAccess.paneState(paneId)
                return SSHConnectionRestoredShell(
                    shell: shell,
                    remoteSessionLifecycle: paneState?.remoteSessionResumeContext,
                    startupActionReplayPending: paneState?
                        .startupActionReplayPending == true
                )
            },
            registerShell: { [weak registry] shell in
                guard ownsConnection() else { return false }
                guard let result = registry?.registerShell(
                    client: client,
                    shellId: shell.id,
                    startToken: startToken,
                    for: paneId,
                    serverId: server.id
                ) else { return false }
                guard result == .accepted else {
                    await client.closeShell(shell.id)
                    return false
                }
                sessionAccess.send(.activeTransport(paneId, shell.transportState))
                return true
            },
            setStartupActionReplayPending: { isPending in
                guard ownsConnection() else { return }
                sessionAccess.send(.startupActionReplayPending(
                    paneId,
                    isPending
                ))
            },
            remoteSessionAttached: { [weak remoteSessionCoordinator] in
                guard ownsConnection() else { return }
                remoteSessionCoordinator?.confirmManagedSession(for: paneId)
                sessionAccess.send(.startupActionReplayPending(
                    paneId,
                    false
                ))
            },
            persistMoshCheckpoint: { shellId in
                guard ownsConnection() else { return }
                await moshRecovery.persistCheckpoint(
                    for: paneId,
                    using: client,
                    shellId: shellId,
                    isCurrentOwner: ownsConnection
                )
            },
            updateTitle: { title in
                guard ownsConnection() else { return }
                sessionAccess.send(.title(paneId, title))
            },
            hasOtherRegistrations: { [weak registry] in
                guard ownsConnection() else { return false }
                return registry?.hasOtherClientReferences(using: client, excluding: paneId) == true
            },
            handleShellEnd: { [weak registry] shellId, reason in
                guard ownsConnection(),
                      registry?.ownsShell(client: client, shellId: shellId, for: paneId) == true else { return }
                sessionAccess.send(.shellEnd(
                    paneId,
                    reason,
                    .ssh(client: client, shellId: shellId)
                ))
            },
            handleFailure: { failure in
                guard ownsConnection() else { return }
                sessionAccess.send(.connectionState(paneId, .failed(failure)))
            },
            workingDirectory: {
                guard ownsConnection(), sessionAccess.shouldApplyWorkingDirectory(paneId) else {
                    return nil
                }
                return sessionAccess.workingDirectory(paneId)
            }
        )
    }
}
