import Foundation
import os.log
import MoshCore
import MoshBootstrap

extension SSHClient {
    struct MoshShellRuntime {
        let session: MoshClientSession
        let output: TerminalOutputChannel
        let streamTask: Task<Void, Never>
    }

    struct PreparedMoshShell: Sendable {
        let session: MoshClientSession
        let pendingOps: [MoshHostOp]
    }

    struct PreparedMoshBootstrap: Sendable {
        let shell: PreparedMoshShell
        let leaseID: UUID
        let lease: RemoteMoshServerLease
    }

    func prepareMoshShellForApplicationBackground(
        _ shellId: UUID
    ) async throws -> MoshSnapshot? {
        guard let runtime = moshShells[shellId] else { return nil }
        return try await runtime.session.prepareForApplicationBackground()
    }

    func resumeMoshShellFromApplicationBackground(_ shellId: UUID) async throws {
        guard let runtime = moshShells[shellId] else { return }
        try await runtime.session.resumeFromApplicationBackground()
    }

    func moshSnapshot(for shellId: UUID) async throws -> MoshSnapshot? {
        guard let runtime = moshShells[shellId] else { return nil }
        return try await runtime.session.makeSnapshot()
    }

    // MARK: - Mosh

    func restoreMoshShell(
        from snapshot: MoshSnapshot,
        cols: Int,
        rows: Int
    ) async throws -> ShellHandle {
        guard !isAborted else { throw SSHError.notConnected }
        guard let wireSize = TerminalGeometryConversion.gridSize(cols: cols, rows: rows) else {
            throw SSHError.unknown("Invalid terminal size \(cols)x\(rows)")
        }

        let generation = moshRuntimeGeneration
        let restoredSession = try await MoshRestoreStartup.run(
            restore: {
                try await MoshClientSession.restore(from: snapshot)
            },
            start: { session in
                try await session.start()
            },
            resize: { session in
                try await session.enqueue(
                    .resize(cols: wireSize.cols, rows: wireSize.rows)
                )
            },
            isCurrent: {
                await self.acceptsMoshRestore(generation)
            },
            stop: { session in
                await session.stop()
            }
        )
        guard acceptsMoshRestore(generation) else {
            await restoredSession.stop()
            throw CancellationError()
        }
        return registerMoshShell(
            PreparedMoshShell(
                session: restoredSession,
                pendingOps: []
            ),
            origin: .restored
        )
    }

    private func acceptsMoshRestore(_ generation: UUID) -> Bool {
        moshRuntimeGeneration == generation && !isAborted
    }

    func prepareMoshShell(
        using expectedSession: SSHSession,
        cols: Int,
        rows: Int,
        startupCommand: String?,
        terminalType: RemoteTerminalType
    ) async throws -> PreparedMoshBootstrap {
        let configuredHost = connectedServer?.host ?? ""
        let peerHost = await expectedSession.remoteEndpointHost()
        do {
            try validateShellStartupSession(expectedSession)
        } catch {
            if error is CancellationError {
                throw CancellationError()
            }
            throw MoshStartupFailure(
                stage: .beforeUDPClient,
                underlying: moshStartupError(
                    error,
                    fallback: .disconnectedBeforeShellRequest
                )
            )
        }
        let candidateHosts = MoshEndpointCandidatePolicy.hosts(
            configuredHost: configuredHost,
            sshPeerHost: peerHost
        )
        guard !candidateHosts.isEmpty else {
            throw MoshStartupFailure(
                stage: .beforeUDPClient,
                underlying: .moshInvalidEndpoint
            )
        }

        let terminateServer: @Sendable (Int32) async -> Void = { pid in
            await self.moshBootstrap.terminateMoshServer(
                pid: pid,
                execute: { command, timeout in
                    try await SSHClient.runWithDeadline(
                        timeout,
                        onTimeout: { expectedSession.abort() }
                    ) {
                        try await expectedSession.execute(command)
                    }
                }
            )
        }
        let leaseID = UUID()
        let lease = RemoteMoshServerLease(terminate: terminateServer)
        pendingMoshServerLeases[leaseID] = lease

        let bootstrapToken = startupTrace?.begin(.moshBootstrap)
        let connectInfo: MoshServerConnectInfo
        do {
            connectInfo = try await moshBootstrap.bootstrapConnectInfo(
                terminalType: terminalType,
                startCommand: startupCommand,
                portRange: 60001...61000,
                execute: { command, timeout in
                    try await SSHClient.runWithDeadline(
                        timeout,
                        onTimeout: { expectedSession.abort() }
                    ) {
                        try await expectedSession.execute(command)
                    }
                }
            )
            await lease.activate(serverPID: connectInfo.serverPID)
            if let bootstrapToken {
                startupTrace?.end(
                    bootstrapToken,
                    detail: RemoteMoshManager.portClass(Int(connectInfo.port)).rawValue
                )
            }
        } catch {
            if let bootstrapToken {
                startupTrace?.end(
                    bootstrapToken,
                    outcome: "failed",
                    detail: fallbackReason(for: error).rawValue
                )
            }
            await lease.bootstrapFailed()
            pendingMoshServerLeases.removeValue(forKey: leaseID)
            if error is CancellationError {
                throw CancellationError()
            }
            throw MoshStartupFailure(
                stage: .beforeUDPClient,
                underlying: moshStartupError(
                    error,
                    fallback: .moshBootstrapFailed("mosh-server could not start")
                )
            )
        }

        do {
            let preparedShell = try await prepareMoshShellStartup(
                using: expectedSession,
                configuredHost: configuredHost,
                candidateHosts: candidateHosts,
                connectInfo: connectInfo,
                cols: cols,
                rows: rows
            )
            return PreparedMoshBootstrap(
                shell: preparedShell,
                leaseID: leaseID,
                lease: lease
            )
        } catch {
            await lease.cleanup()
            pendingMoshServerLeases.removeValue(forKey: leaseID)
            throw error
        }
    }

    func discardPreparedMoshShell(_ prepared: PreparedMoshBootstrap) async {
        await prepared.lease.cleanup()
        await prepared.shell.session.stop()
        pendingMoshServerLeases.removeValue(forKey: prepared.leaseID)
    }
}
