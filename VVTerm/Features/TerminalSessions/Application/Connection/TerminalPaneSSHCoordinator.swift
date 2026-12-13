import Foundation
import os.log

@MainActor
final class TerminalPaneSSHCoordinator {
    let paneId: UUID
    let server: Server
    let credentials: ServerCredentials
    let sshClient: SSHClient
    let tabManager: TerminalTabManager

    private let richPasteRuntime: TerminalRichPasteRuntime
    private let failureOutput: @MainActor @Sendable (TerminalConnectionFailure) -> Data?
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "VVTerm", category: "SSHPane")

    init(
        paneId: UUID,
        server: Server,
        credentials: ServerCredentials,
        sshClient: SSHClient,
        tabManager: TerminalTabManager,
        failureOutput: @escaping @MainActor @Sendable (TerminalConnectionFailure) -> Data?
    ) {
        self.paneId = paneId
        self.server = server
        self.credentials = credentials
        self.sshClient = sshClient
        self.tabManager = tabManager
        self.failureOutput = failureOutput
        self.richPasteRuntime = tabManager.richPasteRuntimeStore.runtime(
            for: paneId,
            tabManager: tabManager
        )
    }

    @MainActor
    func installRichPasteInterception(on terminal: any TerminalSurface) {
        richPasteRuntime.install(on: terminal)
    }

    @MainActor
    func sendToSSH(_ data: Data) {
        tabManager.transportCoordinator.sendSSHInput(data, for: paneId)
    }

    @MainActor
    func handleResize(cols: Int, rows: Int, pixelSize: TerminalPixelSize?) {
        tabManager.transportCoordinator.resizeSSH(
            for: paneId,
            cols: cols,
            rows: rows,
            pixelSize: pixelSize
        )
    }

    func startSSHConnection(terminal: any TerminalSurface) {
        let paneId = self.paneId
        if tabManager.transportCoordinator.activeSSHRoute(for: paneId) != nil {
            tabManager.updatePaneState(paneId, connectionState: .connected)
            logger.debug("Reusing existing shell for pane \(paneId.uuidString, privacy: .public)")
            return
        }

        let sshClient = self.sshClient
        let tabManager = self.tabManager
        let server = self.server
        let credentials = self.credentials
        let logger = self.logger
        let failureOutput = self.failureOutput
        let transport = SSHConnectionRunnerTransport.live(client: sshClient)
        let initialTerminalState = Self.initialTerminalState(for: terminal)
        let hasEstablishedConnection = tabManager.sessionState
            .paneState(for: paneId)?.hasEstablishedConnection == true
        guard tabManager.transportCoordinator.startSSHConnectionTask(
            for: paneId,
            server: server,
            client: sshClient,
            operation: { [weak terminal] context in
                await Self.runConnection(
                    paneId: paneId,
                    server: server,
                    credentials: credentials,
                    sshClient: sshClient,
                    tabManager: tabManager,
                    transport: transport,
                    initialTerminalState: initialTerminalState,
                    currentTerminalState: { [weak terminal] in
                        terminal.map(Self.initialTerminalState(for:)) ?? initialTerminalState
                    },
                    currentTerminalGeometry: { [weak terminal] in
                        terminal?.terminalGeometry
                    },
                    context: context,
                    hasEstablishedConnection: hasEstablishedConnection,
                    logger: logger,
                    publishDetectedSystem: { identity in
                        await tabManager.publishDetectedSystem(
                            identity,
                            detectedFor: server
                        )
                    },
                    writeOutput: { [weak terminal] data in
                        guard context.isCurrent(), let terminal else { return false }
                        return await terminal.receiveTerminalOutput(data)
                    },
                    reportFailure: { [weak terminal] failure in
                        guard context.isCurrent() else { return }
                        if let data = failureOutput(failure) {
                            _ = await terminal?.receiveTerminalOutput(data)
                        }
                    }
                )
            }
        ) else {
            if tabManager.transportCoordinator.activeSSHRoute(for: paneId) != nil {
                tabManager.updatePaneState(paneId, connectionState: .connected)
            }
            logger.debug("Shell start already in progress for pane \(paneId.uuidString, privacy: .public)")
            return
        }
    }

    private static func runConnection(
        paneId: UUID,
        server: Server,
        credentials: ServerCredentials,
        sshClient: SSHClient,
        tabManager: TerminalTabManager,
        transport: SSHConnectionRunnerTransport,
        initialTerminalState: SSHConnectionInitialTerminalState,
        currentTerminalState: @MainActor @escaping @Sendable () -> SSHConnectionInitialTerminalState,
        currentTerminalGeometry: @MainActor @escaping @Sendable () -> TerminalSurfaceGeometry?,
        context: TerminalSSHConnectionContext,
        hasEstablishedConnection: Bool,
        logger: Logger,
        publishDetectedSystem: @MainActor @escaping @Sendable (RemoteSystemIdentity) async -> Void,
        writeOutput: @MainActor @escaping @Sendable (Data) async -> Bool,
        reportFailure: @MainActor @escaping @Sendable (TerminalConnectionFailure) async -> Void
    ) async {
        var systemIdentityTask: Task<Void, Never>?
        defer { systemIdentityTask?.cancel() }
        let syncLiveGeometry: @MainActor @Sendable () -> Void = {
            guard let geometry = currentTerminalGeometry() else { return }
            tabManager.transportCoordinator.resizeSSH(
                for: paneId,
                cols: geometry.columns,
                rows: geometry.rows,
                pixelSize: geometry.pixelSize,
                immediate: true
            )
        }
        await SSHConnectionRunner.run(
            server: server,
            credentials: credentials,
            transport: transport,
            initialTerminalState: initialTerminalState,
            currentTerminalState: currentTerminalState,
            logger: logger,
            shouldContinueConnection: context.isCurrent,
            onAttempt: { attempt in
                context.updateConnectionState(
                    TerminalConnectionAttemptPolicy.state(
                        attempt: attempt,
                        hasEstablishedConnection: hasEstablishedConnection
                    )
                )
            },
            startupPlan: context.startupPlan,
            setStartupActionReplayGuard: context
                .setStartupActionReplayPending,
            onRemoteSessionAttached: {
                context.remoteSessionAttached()
                syncLiveGeometry()
            },
            restoreMoshShell: context.restoreMoshShell,
            registerShell: { shell, startupPlan in
                guard await context.registerShell(shell) else { return false }
                syncLiveGeometry()
                if startupPlan.remoteSessionLifecycle == nil {
                    context.setStartupActionReplayPending(
                        startupPlan.mayExecuteStandaloneUserStartupAction
                    )
                }
                context.updateConnectionState(.connected)
                if shell.origin == .fresh,
                   startupPlan.allowsPostLaunchWorkingDirectoryRestore,
                   let cwd = context.workingDirectory() {
                    await applyWorkingDirectory(
                        cwd,
                        shellId: shell.id,
                        sshClient: sshClient,
                        logger: logger
                    )
                }
                guard server.connectionMode != .rex else { return true }
                systemIdentityTask?.cancel()
                systemIdentityTask = Task { @concurrent in
                    guard let identity = await sshClient.remoteSystemIdentity(),
                          !Task.isCancelled, await context.isCurrent() else { return }
                    await publishDetectedSystem(identity)
                }
                if shell.transport == .mosh {
                    await context.persistMoshCheckpoint(shell.id)
                }
                return true
            },
            onTitleChange: context.updateTitle,
            writeOutput: writeOutput,
            shouldResetClient: { sshError in
                switch sshError {
                case .notConnected,
                     .disconnectedBeforeShellRequest,
                     .connectionFailed,
                     .socketError,
                     .timeout:
                    return true
                case .channelOpenFailed,
                     .ptyRequestFailed,
                     .shellRequestFailed:
                    let hasOtherRegistrations = await context.hasOtherRegistrations()
                    return !hasOtherRegistrations
                case .authenticationFailed,
                     .tailscaleAuthenticationNotAccepted,
                     .cloudflareConfigurationRequired,
                     .cloudflareAuthenticationFailed,
                     .cloudflareTunnelFailed,
                     .hostKeyApprovalRequired,
                     .hostKeyVerificationFailed,
                     .moshServerMissing,
                     .moshServerRuntimeBroken,
                     .moshBootstrapFailed,
                     .moshSessionFailed,
                     .moshInvalidEndpoint,
                     .moshUDPTimeout,
                     .moshClientSessionFailed,
                     .startupCommandMayHaveRun,
                     .processRequestDenied,
                     .processRequestOutcomeUnknown,
                     .managedStartupCommandUnsupported,
                     .persistentSessionStartupCommandConflict,
                     .unsupportedRemoteShellForStartupCommand,
                     .outputLimitExceeded,
                     .unknown:
                    return false
                }
            },
            onProcessExit: context.handleShellEnd,
            onFailure: { error in
                guard context.isCurrent() else { return }
                let failure = TerminalConnectionFailure.transport(error)
                await reportFailure(failure)
                context.handleFailure(failure)
            }
        )
    }

    private static func initialTerminalState(
        for terminal: any TerminalSurface
    ) -> SSHConnectionInitialTerminalState {
        let geometry = terminal.terminalGeometry
        return SSHConnectionInitialTerminalState(
            columns: geometry?.columns ?? 80,
            rows: geometry?.rows ?? 24,
            pixelSize: geometry?.pixelSize
        )
    }

    private static func applyWorkingDirectory(
        _ cwd: String,
        shellId: UUID,
        sshClient: SSHClient,
        logger: Logger
    ) async {
        let environment = await sshClient.remoteEnvironment()
        guard environment.shellProfile.family != .unknown else { return }
        let restorePlan = RemoteTerminalBootstrap.workingDirectoryRestorePlan(
            for: cwd,
            environment: environment
        )
        guard case .command(let command) = restorePlan else {
            if case .keepDefault(let reason) = restorePlan {
                logger.warning(
                    "Keeping the default remote directory [reason: \(reason.rawValue, privacy: .public)]"
                )
            }
            return
        }
        guard let payload = command.data(using: .utf8) else { return }
        try? await sshClient.write(payload, to: shellId)
    }
}
