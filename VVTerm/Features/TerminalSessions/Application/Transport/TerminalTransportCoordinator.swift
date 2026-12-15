import Foundation
import os.log

nonisolated enum TerminalTransportEndOwnership: Sendable {
    case ssh(client: SSHClient, shellId: UUID)
    case eternalTerminal(runtimeToken: UUID)
}

@MainActor
struct TerminalTransportSessionAccess {
    let paneState: (UUID) -> TerminalPaneState?
    let allPaneStates: () -> [TerminalPaneState]
    let selectedTab: (UUID) -> TerminalTab?
    let tabs: (UUID) -> [TerminalTab]
    let containsPane: (UUID) -> Bool
    let workingDirectory: (UUID) -> String?
    let shouldApplyWorkingDirectory: (UUID) -> Bool
    let send: (TerminalTransportSessionEvent) -> Void
}

nonisolated enum TerminalTransportSessionEvent: Sendable {
    case activeTransport(UUID, ShellTransportState)
    case eternalTerminalResumeContext(UUID, RemoteSessionLifecycleContext?)
    case startupActionReplayPending(UUID, Bool)
    case connectionState(UUID, ConnectionState)
    case title(UUID, String)
    case shellEnd(UUID, TerminalShellEndReason, TerminalTransportEndOwnership?)
}

/// Owns terminal transport identities, tasks, resumable state, and cleanup.
@MainActor
final class TerminalTransportCoordinator {
    typealias SSHOwnership = (
        registration: SSHShellRegistry.Registration?,
        pendingStart: SSHShellRegistry.StartContext?
    )

    let lifetime: TerminalTransportLifetime
    var registry: TerminalTransportRegistry<EternalTerminalRuntime> {
        lifetime.registry
    }
    private let sshClientFactory: SSHClientFactory
    #if DEBUG
    var eternalTerminalResumeStore: any EternalTerminalResumeStoring
    let defaultEternalTerminalResumeStore: any EternalTerminalResumeStoring
    #else
    let eternalTerminalResumeStore: any EternalTerminalResumeStoring
    #endif
    let moshRecovery: any TerminalMoshRecoveryServicing
    let remoteMosh: any TerminalRemoteMoshServicing
    private let eternalTerminalRuntimeDependencies: EternalTerminalRuntimeDependencies
    let sessionAccess: TerminalTransportSessionAccess
    let remoteSessionCoordinator: TerminalRemoteSessionCoordinator
    let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "VVTerm",
        category: "TerminalTransportCoordinator"
    )

    init(
        lifetime: TerminalTransportLifetime,
        sshClientFactory: SSHClientFactory,
        eternalTerminalResumeStore: any EternalTerminalResumeStoring,
        moshRecovery: any TerminalMoshRecoveryServicing,
        remoteMosh: any TerminalRemoteMoshServicing,
        eternalTerminalRuntimeDependencies: EternalTerminalRuntimeDependencies,
        sessionAccess: TerminalTransportSessionAccess,
        remoteSessionCoordinator: TerminalRemoteSessionCoordinator
    ) {
        self.lifetime = lifetime
        self.sshClientFactory = sshClientFactory
        self.eternalTerminalResumeStore = eternalTerminalResumeStore
        #if DEBUG
        defaultEternalTerminalResumeStore = eternalTerminalResumeStore
        #endif
        self.moshRecovery = moshRecovery
        self.remoteMosh = remoteMosh
        self.eternalTerminalRuntimeDependencies = eternalTerminalRuntimeDependencies
        self.sessionAccess = sessionAccess
        self.remoteSessionCoordinator = remoteSessionCoordinator
    }

    var ownedPaneIds: Set<UUID> {
        registry.ownedPaneIds
    }

    func makeSSHClient() -> SSHClient {
        sshClientFactory.makeClient()
    }

    func hasLiveTransport(for paneId: UUID) -> Bool {
        registry.hasLiveTransport(for: paneId)
    }

    func activeSSHRoute(for paneId: UUID) -> (client: SSHClient, shellId: UUID)? {
        guard let route = registry.shellRoute(for: paneId) else { return nil }
        return (route.client, route.shellId)
    }

    func handleShellEnd(
        for paneId: UUID,
        client: SSHClient,
        shellId: UUID,
        reason: TerminalShellEndReason
    ) {
        guard registry.ownsShell(client: client, shellId: shellId, for: paneId) else {
            logger.info("Ignoring stale shell end for pane \(paneId.uuidString, privacy: .public)")
            return
        }
        sessionAccess.send(.shellEnd(
            paneId,
            reason,
            .ssh(client: client, shellId: shellId)
        ))
    }

    func connectionOwnershipToken(for paneId: UUID) -> SSHShellRegistry.StartToken? {
        registry.connectionStartToken(for: paneId)
    }

    func focusTerminal(for paneId: UUID) {
        guard sessionAccess.paneState(paneId)?.activeTransport == .rex,
              let route = registry.shellRoute(for: paneId) else { return }
        lifetime.writeQueue(for: paneId).enqueueAction { [weak registry, logger] in
            guard registry?.ownsShell(client: route.client, shellId: route.shellId, for: paneId) == true else { return }
            do {
                try await route.client.takeRexControl(for: route.shellId)
            } catch {
                logger.error("Failed to take Rex terminal control: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func sendSSHInput(_ data: Data, for paneId: UUID) {
        guard let route = registry.shellRoute(for: paneId) else { return }
        let queue = lifetime.writeQueue(for: paneId)
        let registry = registry
        let logger = logger
        queue.enqueue(data, routeID: route.shellId) { [weak registry] data in
            guard registry?.ownsShell(
                client: route.client,
                shellId: route.shellId,
                for: paneId
            ) == true else { return }
            do {
                try await route.client.write(data, to: route.shellId)
            } catch {
                logger.error("Failed to send to SSH: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func resizeSSH(
        for paneId: UUID,
        cols: Int,
        rows: Int,
        pixelSize: TerminalPixelSize?,
        immediate: Bool = false
    ) {
        guard cols > 0, rows > 0,
              let route = registry.shellRoute(for: paneId) else { return }
        let state = TerminalTransportLifetime.SSHResizeState(
            clientIdentity: ObjectIdentifier(route.client),
            shellId: route.shellId,
            cols: cols,
            rows: rows,
            pixelSize: pixelSize
        )
        let registry = registry
        let logger = logger
        lifetime.scheduleCoalescedResize(
            for: paneId,
            state: state,
            debounce: immediate ? .zero : TerminalTransportLifetime.defaultResizeCoalesceDelay
        ) { [weak registry] in
            guard registry?.ownsShell(
                client: route.client,
                shellId: route.shellId,
                for: paneId
            ) == true else { return false }
            do {
                try await route.client.resize(
                    cols: cols,
                    rows: rows,
                    pixelSize: pixelSize,
                    for: route.shellId
                )
                return true
            } catch {
                guard !Task.isCancelled else { return false }
                logger.warning("Failed to resize PTY: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }
    }

    func hasEternalTerminalRuntime(for paneId: UUID) -> Bool {
        registry.runtime(for: paneId) != nil
    }

    func eternalTerminalRuntime(
        for paneId: UUID,
        server: Server,
        credentials: ServerCredentials
    ) -> EternalTerminalRuntime {
        if let runtime = registry.runtime(for: paneId) {
            return runtime
        }

        let runtime = EternalTerminalRuntime(
            paneId: paneId,
            server: server,
            credentials: credentials,
            ownerAccess: makeEternalTerminalOwnerAccess(),
            dependencies: eternalTerminalRuntimeDependencies
        )
        _ = registry.runtime(for: paneId) { runtime }
        markEternalTerminalTransport(for: paneId)
        return runtime
    }

    func sendEternalTerminalInput(_ data: Data, for paneId: UUID) {
        registry.runtime(for: paneId)?.send(data)
    }

    func resizeEternalTerminal(
        for paneId: UUID,
        cols: Int,
        rows: Int,
        pixelSize: TerminalPixelSize?
    ) {
        guard let runtime = registry.runtime(for: paneId) else { return }
        runtime.resize(cols: cols, rows: rows, pixelSize: pixelSize)
        runtime.startIfNeeded()
    }

    func isCurrentEternalTerminalRuntime(
        _ runtime: EternalTerminalRuntime,
        for paneId: UUID
    ) -> Bool {
        registry.isCurrentRuntime(runtime, for: paneId)
    }

    func unregisterEternalTerminalRuntime(
        for paneId: UUID,
        killingManagedRemoteSession identifier: RemoteSessionIdentifier? = nil
    ) async {
        guard let runtime = registry.runtime(for: paneId),
              detachEternalTerminalRuntime(for: paneId, ifOwnedBy: runtime) else { return }
        if let identifier {
            await remoteSessionCoordinator.killSession(identifier, using: runtime)
        }
        await runtime.close()
    }

    func unregisterEternalTerminalRuntimeIfPaneWasRemoved(for paneId: UUID) {
        guard !sessionAccess.containsPane(paneId),
              let runtime = registry.runtime(for: paneId),
              registry.detachRuntime(runtime, for: paneId) else { return }
        Task { await runtime.close() }
    }

    func unregisterEternalTerminalRuntime(
        for paneId: UUID,
        ifOwnedBy runtime: EternalTerminalRuntime
    ) async {
        guard detachEternalTerminalRuntime(for: paneId, ifOwnedBy: runtime) else { return }
        await runtime.close()
    }

    func unregisterEternalTerminalRuntime(
        for paneId: UUID,
        ifOwnedByToken token: UUID
    ) async {
        guard let runtime = registry.runtime(for: paneId),
              runtime.identityToken == token else { return }
        await unregisterEternalTerminalRuntime(for: paneId, ifOwnedBy: runtime)
    }

    @discardableResult
    func detachEternalTerminalRuntime(
        for paneId: UUID,
        ifOwnedBy runtime: EternalTerminalRuntime
    ) -> Bool {
        guard registry.detachRuntime(runtime, for: paneId) else { return false }
        if sessionAccess.containsPane(paneId) {
            sessionAccess.send(.activeTransport(paneId, .ssh))
        }
        return true
    }

    func beginEternalTerminalNetworkRecoveryProbe(for paneId: UUID) async -> UUID? {
        await registry.runtime(for: paneId)?.beginNetworkRecoveryProbe()
    }

    func notifyEternalTerminalNetworkPathChanged(for paneId: UUID) {
        guard let runtime = registry.runtime(for: paneId) else { return }
        Task { await runtime.notifyNetworkPathChanged() }
    }

    func completedEternalTerminalNetworkRecoveryProbe(
        _ probeId: UUID,
        for paneId: UUID
    ) -> Bool {
        registry.runtime(for: paneId)?.completedNetworkRecoveryProbe(probeId) == true
    }

    #if os(macOS)
    func hasVerifiedLiveTransport(
        for paneId: UUID,
        eternalTerminalProbeID: UUID? = nil
    ) async -> Bool {
        guard let paneState = sessionAccess.paneState(paneId) else { return false }
        if paneState.activeTransport == .eternalTerminal {
            let runtime = registry.runtime(for: paneId)
            let completedProbe = eternalTerminalProbeID.map {
                runtime?.completedNetworkRecoveryProbe($0) == true
            } ?? false
            return MacTerminalRecoveryPolicy.hasVerifiedLiveTransport(
                connectionState: paneState.connectionState,
                activeTransport: paneState.activeTransport,
                hasEternalTerminalRuntime: runtime != nil,
                hasShellOwnership: false,
                transportIsLive: completedProbe
            )
        }

        let route = registry.shellRoute(for: paneId)
        let transportIsLive = if let route {
            await route.client.probeLiveTransport(
                shellId: route.shellId,
                transport: paneState.activeTransport
            )
        } else {
            false
        }
        return MacTerminalRecoveryPolicy.hasVerifiedLiveTransport(
            connectionState: paneState.connectionState,
            activeTransport: paneState.activeTransport,
            hasEternalTerminalRuntime: registry.runtime(for: paneId) != nil,
            hasShellOwnership: route != nil,
            transportIsLive: transportIsLive
        )
    }
    #endif

    func hasEternalTerminalCheckpoint(for paneId: UUID) -> Bool {
        eternalTerminalResumeStore.hasCheckpoint(for: paneId)
    }

    func hasMoshCheckpoint(for paneId: UUID) -> Bool {
        moshRecovery.hasCheckpoint(for: paneId)
    }
}
