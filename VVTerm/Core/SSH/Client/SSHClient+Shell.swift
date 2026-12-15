import Foundation
import os.log
import MoshCore

extension SSHClient {
    // MARK: - Shell

    func startShell(
        cols: Int = 80,
        rows: Int = 24,
        pixelSize: TerminalPixelSize? = nil,
        startupCommand: String? = nil,
        mayExecuteUserStartupAction: Bool = true,
        startupShellProfile: RemoteShellProfile? = nil
    ) async throws -> ShellHandle {
        try Task.checkCancellation()
        guard !isAborted, let sshSession = session else {
            throw SSHError.disconnectedBeforeShellRequest
        }

        let connectionMode = connectedServer?.connectionMode ?? .standard
        var environment = await remoteEnvironment()
        if let startupShellProfile {
            environment = RemoteEnvironment(
                platform: environment.platform, shellProfile: startupShellProfile,
                activeShellName: environment.activeShellName,
                powerShellExecutable: environment.powerShellExecutable
            )
        }
        try validateShellStartupSessionBeforeShellRequest(sshSession)
        let terminalType = await remoteTerminalType()
        try validateShellStartupSessionBeforeShellRequest(sshSession)
        if connectionMode != .mosh {
            let sshShell = try await startValidatedSSHShell(
                using: sshSession,
                cols: cols,
                rows: rows,
                pixelSize: pixelSize,
                startupCommand: startupCommand,
                mayExecuteUserStartupAction: mayExecuteUserStartupAction,
                environment: environment,
                terminalType: terminalType
            )
            return ShellHandle(
                id: sshShell.id,
                stream: sshShell.stream,
                transportState: .ssh
            )
        }

        guard environment.platform != .windows && environment.shellProfile.family == .posix else {
            logger.warning("Mosh requested, but remote environment does not support Mosh runtime. Falling back to SSH.")
            let fallbackToken = startupTrace?.begin(.sshFallback)
            let fallbackShell = try await startValidatedSSHShell(
                using: sshSession,
                cols: cols,
                rows: rows,
                pixelSize: pixelSize,
                startupCommand: startupCommand,
                mayExecuteUserStartupAction: mayExecuteUserStartupAction,
                environment: environment,
                terminalType: terminalType
            )
            if let fallbackToken { startupTrace?.end(fallbackToken, detail: "unsupported_remote") }
            return ShellHandle(
                id: fallbackShell.id,
                stream: fallbackShell.stream,
                transportState: .sshFallback(
                    reason: .unsupportedRemoteCapabilities,
                    diagnostics: MoshFallbackDiagnostics.make(
                        reason: .unsupportedRemoteCapabilities,
                        events: startupTrace?.snapshot() ?? []
                    )
                )
            )
        }

        do {
            let preparedMosh = try await prepareMoshShell(
                using: sshSession,
                cols: cols,
                rows: rows,
                startupCommand: startupCommand,
                terminalType: terminalType
            )
            do {
                try validateShellStartupSession(sshSession)
            } catch {
                await discardPreparedMoshShell(preparedMosh)
                throw MoshStartupFailure(
                    stage: .udpClientStartingOrStarted,
                    underlying: error as? SSHError
                        ?? .moshClientSessionFailed("Mosh startup validation failed")
                )
            }
            pendingMoshServerLeases.removeValue(forKey: preparedMosh.leaseID)
            return registerMoshShell(preparedMosh.shell)
        } catch {
            if error is CancellationError {
                throw CancellationError()
            }
            let moshFailure = error as? MoshStartupFailure
            if Task.isCancelled,
               moshFailure?.stage != .udpClientStartingOrStarted {
                throw CancellationError()
            }
            let moshError = error
            let fallbackReason = fallbackReason(for: moshError)
            if MoshSSHFallbackPolicy.decision(
                after: moshError,
                startupCommand: startupCommand,
                mayExecuteUserStartupAction: mayExecuteUserStartupAction
            ) == .rejectToPreventStartupCommandReplay {
                logger.error(
                    "Mosh startup failed after the startup command may have run. SSH fallback is disabled to prevent replay."
                )
                throw SSHError.startupCommandMayHaveRun
            }
            let underlyingSSHError = moshFailure?.underlying ?? (error as? SSHError)
            if let underlyingSSHError, case .notConnected = underlyingSSHError {
                throw underlyingSSHError
            }
            logger.warning(
                "Mosh startup failed (\(fallbackReason.rawValue, privacy: .public)); using SSH fallback"
            )

            do {
                let fallbackToken = startupTrace?.begin(.sshFallback)
                let fallbackShell = try await startValidatedSSHShell(
                    using: sshSession,
                    cols: cols,
                    rows: rows,
                    pixelSize: pixelSize,
                    startupCommand: startupCommand,
                    mayExecuteUserStartupAction: mayExecuteUserStartupAction,
                    environment: environment,
                    terminalType: terminalType
                )
                if let fallbackToken {
                    startupTrace?.end(fallbackToken, detail: fallbackReason.rawValue)
                }
                return ShellHandle(
                    id: fallbackShell.id,
                    stream: fallbackShell.stream,
                    transportState: .sshFallback(
                        reason: fallbackReason,
                        diagnostics: MoshFallbackDiagnostics.make(
                            reason: fallbackReason,
                            events: startupTrace?.snapshot() ?? []
                        )
                    )
                )
            } catch {
                if error is CancellationError || Task.isCancelled {
                    throw CancellationError()
                }
                throw MoshSSHFallbackPolicy.fallbackFailure(
                    moshError: moshError,
                    fallbackError: error
                )
            }
        }
    }

    private func startValidatedSSHShell(
        using expectedSession: SSHSession,
        cols: Int,
        rows: Int,
        pixelSize: TerminalPixelSize?,
        startupCommand: String?,
        mayExecuteUserStartupAction: Bool,
        environment: RemoteEnvironment,
        terminalType: RemoteTerminalType
    ) async throws -> ShellHandle {
        try validateShellStartupSessionBeforeShellRequest(expectedSession)
        let stagedScript = try await prepareWindowsShellScript(
            startupCommand, environment: environment, using: expectedSession
        )
        let shell: ShellHandle
        do {
            shell = try await expectedSession.startShell(
                cols: cols,
                rows: rows,
                pixelSize: pixelSize,
                startupCommand: stagedScript?.launcher ?? startupCommand,
                environment: environment,
                terminalType: terminalType
            )
        } catch {
            if let stagedScript {
                await removeWindowsShellScript(stagedScript, using: expectedSession)
            }
            throw error
        }
        do {
            try validateShellStartupSession(expectedSession)
            return shell
        } catch {
            await expectedSession.closeShell(shell.id)
            if mayExecuteUserStartupAction {
                throw SSHError.processRequestOutcomeUnknown
            }
            throw error
        }
    }

    func validateShellStartupSession(_ expectedSession: SSHSession) throws {
        try Task.checkCancellation()
        guard !isAborted,
              let currentSession = session,
              currentSession === expectedSession else {
            throw SSHError.notConnected
        }
    }

    func validateShellStartupSessionBeforeShellRequest(
        _ expectedSession: SSHSession
    ) throws {
        do {
            try validateShellStartupSession(expectedSession)
        } catch SSHError.notConnected {
            throw SSHError.disconnectedBeforeShellRequest
        }
    }

    func registerRexShell(_ runtime: RexTerminalRuntime) throws {
        try Task.checkCancellation()
        guard !isAborted else { throw SSHError.notConnected }
        rexShells[runtime.id] = runtime
    }

    func takeRexControl(for shellId: UUID) async throws {
        try await rexShells[shellId]?.takeControl()
    }

    func write(_ data: Data, to shellId: UUID) async throws {
        if let rex = rexShells[shellId] { return try await rex.write(data) }
        guard !isAborted else {
            throw SSHError.notConnected
        }

        if let runtime = moshShells[shellId] {
            do {
                try await runtime.session.enqueue(.keystrokes(data))
                return
            } catch {
                throw SSHError.moshSessionFailed(error.localizedDescription)
            }
        }

        guard let session = session else {
            throw SSHError.notConnected
        }
        try await session.write(data, to: shellId)
    }

    func resize(
        cols: Int,
        rows: Int,
        pixelSize: TerminalPixelSize? = nil,
        for shellId: UUID
    ) async throws {
        if let rex = rexShells[shellId] {
            return try await rex.resize(columns: cols, rows: rows, pixelSize: pixelSize)
        }
        if let runtime = moshShells[shellId] {
            guard let wireSize = TerminalGeometryConversion.gridSize(cols: cols, rows: rows) else {
                throw SSHError.unknown("Invalid terminal size \(cols)x\(rows)")
            }
            do {
                try await runtime.session.enqueue(.resize(cols: wireSize.cols, rows: wireSize.rows))
                return
            } catch {
                throw SSHError.moshSessionFailed(error.localizedDescription)
            }
        }

        guard let session = session else {
            throw SSHError.notConnected
        }
        try await session.resize(
            cols: cols,
            rows: rows,
            pixelSize: pixelSize,
            for: shellId
        )
    }

    func closeShell(_ shellId: UUID) async {
        if let rex = rexShells.removeValue(forKey: shellId) { return await rex.close() }
        if let runtime = moshShells.removeValue(forKey: shellId) {
            runtime.streamTask.cancel()
            await runtime.output.cancel()
            await runtime.session.stop()
            return
        }

        guard let session = session else { return }
        await session.closeShell(shellId)
    }
}
