import Foundation
import os.log

extension TerminalTransportCoordinator {
    func prepareResumableSessionsForApplicationBackground() async {
        await registry.forEachRuntime { runtime in
            await runtime.prepareForApplicationBackground()
        }
        for route in activeMoshRoutes() {
            await moshRecovery.prepareForApplicationBackground(
                for: route.paneId,
                using: route.client,
                shellId: route.shellId,
                isCurrentOwner: { [weak registry = self.registry] in
                    registry?.ownsShell(
                        client: route.client,
                        shellId: route.shellId,
                        for: route.paneId
                    ) == true
                }
            )
        }
    }

    func resumeResumableSessionsFromApplicationBackground() async {
        await registry.forEachRuntime { runtime in
            await runtime.resumeFromApplicationBackground()
        }
        for route in activeMoshRoutes() {
            await moshRecovery.resumeFromApplicationBackground(
                for: route.paneId,
                using: route.client,
                shellId: route.shellId,
                isCurrentOwner: { [weak registry = self.registry] in
                    registry?.ownsShell(
                        client: route.client,
                        shellId: route.shellId,
                        for: route.paneId
                    ) == true
                }
            )
        }
    }

    func prepareTransportForReconnect(_ paneId: UUID) async throws {
        logger.info("Reconnect transport cleanup pane=\(paneId.uuidString, privacy: .public)")
        let runtime = registry.runtime(for: paneId)
        if let runtime {
            try await runtime.prepareForReconnect()
            try Task.checkCancellation()
            guard registry.isCurrentRuntime(runtime, for: paneId) else { return }
        }
        registry.cancelConnectionTask(for: paneId)
        let client = registry.connectionClient(for: paneId)
        let shellId = registry.shellId(for: paneId)
        let startToken = registry.connectionStartToken(for: paneId)
        let detachedRuntime = runtime.flatMap {
            detachEternalTerminalRuntime(for: paneId, ifOwnedBy: $0) ? $0 : nil
        }

        if let client,
           !registry.hasOtherClientReferences(using: client, excluding: paneId) {
            await client.abortConnection()
        }
        detachedRuntime?.abortConnection()

        async let sshCleanup: Void = {
            if let client, let shellId {
                await unregisterSSHClient(
                    for: paneId,
                    ifOwnedBy: client,
                    shellId: shellId
                )
            } else if let startToken {
                await unregisterSSHClient(for: paneId, ifOwnedBy: startToken)
            }
        }()
        async let eternalTerminalCleanup: Void = detachedRuntime?.close() ?? ()
        _ = await (sshCleanup, eternalTerminalCleanup)
    }

    @discardableResult
    func registerSSHClient(
        _ client: SSHClient,
        shellId: UUID,
        startToken: SSHShellRegistry.StartToken,
        for paneId: UUID,
        serverId: UUID,
        transportState: ShellTransportState = .ssh
    ) async -> Bool {
        let result = registry.registerShell(
            client: client,
            shellId: shellId,
            startToken: startToken,
            for: paneId,
            serverId: serverId
        )
        guard result == .accepted else {
            logger.warning("Ignoring stale shell registration for pane \(paneId.uuidString, privacy: .public)")
            await performTrackedConnectionCleanup(for: client) {
                await client.closeShell(shellId)
            }
            return false
        }

        logger.info(
            "Shell registered monotonic=\(Foundation.ProcessInfo.processInfo.systemUptime, privacy: .public) pane=\(paneId.uuidString, privacy: .public) start=\(startToken.id.uuidString, privacy: .public)"
        )
        sessionAccess.send(.activeTransport(paneId, transportState))
        return true
    }

    func unregisterSSHClient(for paneId: UUID) async {
        await unregisterSSHClient(
            for: paneId,
            killingManagedRemoteSession: nil,
            beforeCleanup: nil
        )
    }

    func unregisterSSHClient(
        for paneId: UUID,
        ifOwnedBy client: SSHClient,
        shellId: UUID
    ) async {
        guard registry.ownsShell(client: client, shellId: shellId, for: paneId) else { return }
        await unregisterSSHClient(for: paneId)
    }

    func unregisterSSHClient(
        for paneId: UUID,
        ifOwnedBy startToken: SSHShellRegistry.StartToken
    ) async {
        guard registry.ownsConnection(startToken: startToken, for: paneId) else { return }
        await unregisterSSHClient(for: paneId)
    }

    @discardableResult
    func startSSHConnectionTask(
        for paneId: UUID,
        server: Server,
        client: SSHClient,
        operation: @escaping @Sendable (TerminalSSHConnectionContext) async -> Void
    ) -> Bool {
        guard let startToken = beginShellStart(for: paneId, client: client) else {
            return false
        }

        let registry = registry
        let sessionAccess = sessionAccess
        let remoteSessionCoordinator = remoteSessionCoordinator
        let moshRecovery = moshRecovery
        let taskId = registry.startConnectionTask(for: paneId) { [weak registry, weak remoteSessionCoordinator] taskId in
            guard let context = await Self.makeSSHConnectionContext(
                taskId: taskId,
                startToken: startToken,
                paneId: paneId,
                server: server,
                client: client,
                registry: registry,
                sessionAccess: sessionAccess,
                remoteSessionCoordinator: remoteSessionCoordinator,
                moshRecovery: moshRecovery
            ) else { return }
            await operation(context)
            await registry?.finishShellStart(
                for: paneId,
                client: client,
                startToken: startToken
            )
        }
        guard taskId != nil else {
            registry.finishShellStart(for: paneId, client: client, startToken: startToken)
            return false
        }
        return true
    }

    func isTransportStartInFlight(for paneId: UUID) -> Bool {
        let result = registry.shellStartStatus(for: paneId)
        handleStaleShellStartContext(
            result.staleContext,
            logMessage: "Cleared stale pane shell-start in-flight flag for",
            paneId: paneId
        )
        return result.inFlight || registry.runtime(for: paneId)?.isStartInFlight == true
    }

    func isCurrentShellOwner(
        for paneId: UUID,
        client: SSHClient,
        startToken: SSHShellRegistry.StartToken
    ) -> Bool {
        sessionAccess.containsPane(paneId)
            && registry.ownsConnection(
                client: client,
                startToken: startToken,
                for: paneId
            )
    }

    func sshClient(for serverId: UUID) -> SSHClient? {
        preferredSSHClient(for: serverId, allowPendingStart: true)
    }

    func sharedStatsClient(for serverId: UUID) -> SSHClient? {
        guard selectedTransport(for: serverId) != .mosh else { return nil }
        return preferredSSHClient(for: serverId, allowPendingStart: false)
    }

    func cancelConnectionTask(for paneId: UUID) {
        registry.cancelConnectionTask(for: paneId)
    }

    func removePane(
        _ paneId: UUID,
        deletingResumableState: Bool,
        killingManagedRemoteSession identifier: RemoteSessionIdentifier?
    ) {
        let shellOwnership = detachSSHOwnership(for: paneId)
        let runtime = registry.runtime(for: paneId)
        if let runtime {
            _ = registry.detachRuntime(runtime, for: paneId)
        }
        if deletingResumableState {
            deleteResumableState(for: paneId)
        }

        let registry = registry
        let remoteSessionCoordinator = remoteSessionCoordinator
        Task { @MainActor in
            await Self.cleanupSSHOwnership(
                shellOwnership,
                registry: registry,
                remoteSessionCoordinator: remoteSessionCoordinator,
                killingManagedRemoteSession: identifier,
                beforeCleanup: nil
            )
            if let runtime {
                if let identifier {
                    await remoteSessionCoordinator.killSession(identifier, using: runtime)
                }
                await runtime.close()
            }
        }
    }

    func beginApplicationTermination(paneIds: Set<UUID>) -> Task<Void, Never> {
        let ownedPaneIds = paneIds.union(registry.ownedPaneIds)
        for paneId in ownedPaneIds {
            registry.cancelConnectionTask(for: paneId)
        }
        // The returned task is the termination operation. Its caller awaits it,
        // so it intentionally keeps the coordinator alive until cleanup ends.
        return Task { [self] in
            await self.prepareResumableSessionsForApplicationBackground()
            for paneId in ownedPaneIds {
                await self.unregisterSSHClient(for: paneId)
                await self.unregisterEternalTerminalRuntime(for: paneId)
            }
        }
    }

    func installMoshServer(for paneId: UUID) async throws {
        guard let registration = registry.shellRegistration(for: paneId) else {
            throw SSHError.notConnected
        }
        try await remoteMosh.installMoshServer(using: registration.client)
    }

    #if DEBUG
    func setEternalTerminalResumeStoreForTesting(
        _ store: any EternalTerminalResumeStoring
    ) {
        eternalTerminalResumeStore = store
    }

    func resetForTesting() async {
        let drainedTransports = lifetime.drain()
        eternalTerminalResumeStore = defaultEternalTerminalResumeStore
        for client in drainedTransports.clients {
            await client.disconnect()
        }
        for runtime in drainedTransports.runtimes {
            await runtime.close()
        }
    }
    #endif

    func makeEternalTerminalOwnerAccess() -> EternalTerminalRuntimeOwnerAccess {
        let registry = registry
        let sessionAccess = sessionAccess
        let remoteSessionCoordinator = remoteSessionCoordinator
        return EternalTerminalRuntimeOwnerAccess(
            isCurrent: { [weak registry] paneId, token in
                registry?.runtime(for: paneId)?.identityToken == token
            },
            startupPlan: { [weak remoteSessionCoordinator] paneId, serverId, client, token in
                guard let remoteSessionCoordinator else { throw CancellationError() }
                return try await remoteSessionCoordinator.eternalTerminalStartupPlan(
                    for: paneId,
                    serverID: serverId,
                    client: client,
                    runtimeToken: token
                )
            },
            resumeContext: { paneId in
                sessionAccess.paneState(paneId)?.remoteSessionResumeContext
            },
            setResumeContext: { paneId, context in
                sessionAccess.send(.eternalTerminalResumeContext(paneId, context))
            },
            startupActionReplayPending: { paneId in
                sessionAccess.paneState(paneId)?
                    .startupActionReplayPending == true
            },
            setStartupActionReplayPending: { paneId, isPending in
                sessionAccess.send(.startupActionReplayPending(
                    paneId,
                    isPending
                ))
            },
            remoteSessionAttached: { [weak remoteSessionCoordinator] paneId in
                remoteSessionCoordinator?.confirmManagedSession(for: paneId)
                sessionAccess.send(.startupActionReplayPending(
                    paneId,
                    false
                ))
            },
            updateConnectionState: { paneId, state in
                sessionAccess.send(.connectionState(paneId, state))
            },
            markEternalTerminalTransport: { paneId in
                sessionAccess.send(.activeTransport(paneId, .eternalTerminal))
            },
            handleShellEnd: { paneId, token, reason in
                sessionAccess.send(.shellEnd(
                    paneId,
                    reason,
                    .eternalTerminal(runtimeToken: token)
                ))
            },
            unregister: { [weak registry] paneId, token in
                guard let runtime = registry?.runtime(for: paneId),
                      runtime.identityToken == token,
                      registry?.detachRuntime(runtime, for: paneId) == true else { return }
                if sessionAccess.containsPane(paneId) {
                    sessionAccess.send(.activeTransport(paneId, .ssh))
                }
                await runtime.close()
            }
        )
    }
}
