import Foundation
import os.log
import MoshCore
import MoshBootstrap

extension SSHClient {
    func prepareMoshShellStartup(
        using expectedSession: SSHSession,
        configuredHost: String,
        candidateHosts: [String],
        connectInfo: MoshServerConnectInfo,
        cols: Int,
        rows: Int
    ) async throws -> PreparedMoshShell {
        var dispatchStage = MoshStartupDispatchStage.beforeUDPClient
        do {
            try validateShellStartupSession(expectedSession)
            guard let wireSize = TerminalGeometryConversion.gridSize(
                cols: cols,
                rows: rows
            ) else {
                throw SSHError.unknown("Invalid terminal size \(cols)x\(rows)")
            }

            let startupTimeout = candidateHosts.count > 1
                ? Duration.seconds(4)
                : moshStartupTimeout
            var lastStartupError: Error?
            var moshSession: MoshClientSession?
            var pendingOps: [MoshHostOp] = []

            for host in candidateHosts {
                try validateShellStartupSession(expectedSession)
                let endpointClass = host == configuredHost ? "configured" : "ssh_peer"
                startupTrace?.record(
                    .moshEndpoint,
                    stageMilliseconds: 0,
                    outcome: "selected",
                    detail: endpointClass
                )
                let udpToken = startupTrace?.begin(.moshUDPSession)
                let endpoint = MoshEndpoint(
                    host: host,
                    port: connectInfo.port,
                    keyBase64_22: connectInfo.key
                )
                let candidateSession = MoshClientSession(endpoint: endpoint)

                do {
                    dispatchStage = .udpClientStartingOrStarted
                    pendingOps = try await SSHClient.runWithDeadline(
                        startupTimeout,
                        onTimeout: {
                            Task { await candidateSession.stop() }
                        }
                    ) {
                        try await candidateSession.start()
                        try await candidateSession.enqueue(
                            .resize(cols: wireSize.cols, rows: wireSize.rows)
                        )
                        return try await SSHClient.waitForMoshTransportReadiness {
                            await candidateSession.drainHostOps()
                        }
                    }
                    moshSession = candidateSession
                    if let udpToken {
                        startupTrace?.end(udpToken, detail: endpointClass)
                    }
                    if host != configuredHost {
                        logger.info(
                            "Using SSH peer endpoint for Mosh: \(host, privacy: .private(mask: .hash))"
                        )
                    }
                    break
                } catch {
                    await candidateSession.stop()
                    if let udpToken {
                        startupTrace?.end(
                            udpToken,
                            outcome: "failed",
                            detail: endpointClass
                        )
                    }
                    if error is CancellationError || Task.isCancelled {
                        throw CancellationError()
                    }
                    lastStartupError = error
                    if host != candidateHosts.last {
                        logger.warning(
                            "Mosh startup failed for an endpoint; trying the next candidate"
                        )
                    }
                }
            }

            guard let moshSession else {
                if let sshError = lastStartupError as? SSHError,
                   case .timeout = sshError {
                    throw SSHError.moshUDPTimeout
                }
                throw SSHError.moshClientSessionFailed("Mosh UDP startup failed")
            }

            do {
                try validateShellStartupSession(expectedSession)
                return PreparedMoshShell(
                    session: moshSession,
                    pendingOps: pendingOps
                )
            } catch {
                await moshSession.stop()
                throw error
            }
        } catch {
            if error is CancellationError, dispatchStage == .beforeUDPClient {
                throw CancellationError()
            }
            if let failure = error as? MoshStartupFailure {
                throw failure
            }
            throw MoshStartupFailure(
                stage: dispatchStage,
                underlying: moshStartupError(
                    error,
                    fallback: .moshClientSessionFailed("Mosh UDP startup failed")
                )
            )
        }
    }

    func moshStartupError(
        _ error: Error,
        fallback: SSHError
    ) -> SSHError {
        if let failure = error as? MoshStartupFailure {
            return failure.underlying
        }
        if let sshError = error as? SSHError {
            if case .notConnected = sshError {
                return .disconnectedBeforeShellRequest
            }
            return sshError
        }
        return fallback
    }

    func registerMoshShell(
        _ prepared: PreparedMoshShell,
        origin: ShellStartOrigin = .fresh
    ) -> ShellHandle {
        let shellId = UUID()
        if !prepared.pendingOps.isEmpty {
            logger.info("Mosh: \(prepared.pendingOps.count) pending host ops before stream creation")
        }

        let output = TerminalOutputChannel(overflowPolicy: .rejectNewData)
        let moshLogger = logger
        let trace = startupTrace
        let streamTask = Task { [weak self] in
            var totalBytes = 0
            var shouldContinue = true

            for op in prepared.pendingOps {
                guard !Task.isCancelled,
                      let bytes = MoshStartupReadiness.visibleTerminalBytes(from: op) else {
                    continue
                }
                trace?.recordOnce(.firstTerminalByte, detail: "mosh")
                guard await output.send(bytes) else {
                    shouldContinue = false
                    break
                }
                let (newTotal, overflow) = totalBytes.addingReportingOverflow(bytes.count)
                totalBytes = overflow ? Int.max : newTotal
            }

            while shouldContinue, !Task.isCancelled {
                let hostOps = await prepared.session.drainHostOps()
                for hostOp in hostOps {
                    guard !Task.isCancelled else {
                        shouldContinue = false
                        break
                    }
                    if let bytes = MoshStartupReadiness.visibleTerminalBytes(from: hostOp) {
                        trace?.recordOnce(.firstTerminalByte, detail: "mosh")
                        guard await output.send(bytes) else {
                            shouldContinue = false
                            break
                        }
                        let (newTotal, overflow) = totalBytes.addingReportingOverflow(bytes.count)
                        totalBytes = overflow ? Int.max : newTotal
                        moshLogger.debug("Mosh host bytes: \(bytes.count)B (total: \(totalBytes))")
                    }
                }

                guard shouldContinue, !Task.isCancelled else { break }
                if hostOps.isEmpty {
                    switch await prepared.session.state {
                    case .idle, .stopped, .failed:
                        shouldContinue = false
                    case .starting, .running, .suspending, .suspended, .stopping:
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                }
            }
            if !Task.isCancelled {
                await output.finish()
                moshLogger.info("Mosh stream ended, total bytes delivered: \(totalBytes)")
                await self?.moshOutputDidFinish(shellId)
            } else {
                await output.cancel()
            }
        }

        moshShells[shellId] = MoshShellRuntime(
            session: prepared.session,
            output: output,
            streamTask: streamTask
        )

        return ShellHandle(
            id: shellId,
            stream: TerminalOutputStream(channel: output),
            transportState: .mosh,
            origin: origin
        )
    }

    private func moshOutputDidFinish(_ shellId: UUID) async {
        guard let runtime = moshShells.removeValue(forKey: shellId) else { return }
        await runtime.session.stop()
    }

    nonisolated static func waitForMoshTransportReadiness(
        pollInterval: Duration = .milliseconds(20),
        draining drainHostOps: @escaping @Sendable () async -> [MoshHostOp]
    ) async throws -> [MoshHostOp] {
        while true {
            try Task.checkCancellation()
            let drained = await drainHostOps()
            if MoshStartupReadiness.isTransportEstablished(by: drained) {
                return drained
            }
            try await Task.sleep(for: pollInterval)
        }
    }

    func fallbackReason(for error: Error) -> MoshFallbackReason {
        let sshError = (error as? MoshStartupFailure)?.underlying
            ?? (error as? SSHError)
        guard let sshError else {
            return .sessionFailed
        }

        switch sshError {
        case .moshServerMissing:
            return .serverMissing
        case .moshServerRuntimeBroken:
            return .serverRuntimeBroken
        case .moshBootstrapFailed:
            return .bootstrapFailed
        case .moshInvalidEndpoint:
            return .invalidEndpoint
        case .moshUDPTimeout:
            return .udpTimeout
        case .moshClientSessionFailed:
            return .clientSessionFailed
        case .moshSessionFailed:
            return .sessionFailed
        case .startupCommandMayHaveRun:
            return .sessionFailed
        default:
            return .sessionFailed
        }
    }
}
