import Foundation
import Darwin
import os.log
import MoshCore
import MoshBootstrap

extension SSHClient {
    func disconnect() async {
        if case .disconnecting(let operation) = lifecycle {
            await operation.task.value
            return
        }

        moshRuntimeGeneration = UUID()

        let activeSession: SSHSession?
        let environmentCoordinator: RemoteEnvironmentCoordinator?
        if case .connected(let state) = lifecycle {
            environmentCoordinator = state.environmentCoordinator
        } else {
            environmentCoordinator = nil
        }
        switch lifecycle {
        case .connecting(let state):
            state.task.cancel()
            state.pendingSession?.abort()
            activeSession = state.pendingSession
        case .connected(let state):
            activeSession = state.session
        case .aborted(let state):
            state.connectTask?.cancel()
            state.session?.abort()
            activeSession = state.session
        case .disconnected, .disconnecting, .failed:
            activeSession = nil
        }

        let pendingMoshServerLeases = Array(self.pendingMoshServerLeases.values)
        self.pendingMoshServerLeases.removeAll()
        let activeRexShells = Array(rexShells.values)
        rexShells.removeAll()
        let activeMoshShells = Array(moshShells.values)
        moshShells.removeAll()

        keepAliveTask?.cancel()
        keepAliveTask = nil

        let operationID = UUID()
        let disconnectTimeout = self.disconnectTimeout
        let cloudflareTransportManager = self.cloudflareTransportManager
        let logger = self.logger
        let task = Task {
            for runtime in activeRexShells { await runtime.close() }
            await environmentCoordinator?.cancel()
            let cleanupFinished = await SSHClient.cleanupPendingMoshServerLeases(
                pendingMoshServerLeases
            )
            if !cleanupFinished {
                logger.warning(
                    "Pending remote mosh-server cleanup exceeded the disconnect coordination window"
                )
            }

            for runtime in activeMoshShells {
                runtime.streamTask.cancel()
                await runtime.output.cancel()
                await runtime.session.stop()
            }

            await SSHClient.disconnectSSHSession(
                activeSession,
                timeout: disconnectTimeout,
                logger: logger
            )
            await SSHClient.disconnectCloudflareTransport(
                cloudflareTransportManager,
                reason: "client disconnect",
                logger: logger
            )
            self.finishDisconnect(operationID: operationID)
            logger.info("Disconnected")
        }
        lifecycle = .disconnecting(DisconnectOperation(id: operationID, task: task))
        await task.value
    }

    // MARK: - Keep Alive

    func startKeepAlive(policy: SSHKeepAlivePolicy) {
        keepAliveTask?.cancel()
        keepAliveTask = nil

        guard case .enabled(let intervalSeconds) = policy else { return }

        keepAliveTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(intervalSeconds))
                guard !Task.isCancelled else { break }
                await session?.sendKeepAlive()
            }
        }
    }

    private func finishDisconnect(operationID: UUID) {
        guard case .disconnecting(let operation) = lifecycle,
              operation.id == operationID else {
            return
        }
        lifecycle = .aborted(
            AbortedState(operationID: nil, session: nil, connectTask: nil)
        )
    }

    nonisolated static func cleanupPendingMoshServerLeases(
        _ leases: [RemoteMoshServerLease]
    ) async -> Bool {
        guard !leases.isEmpty else { return true }

        // This task is deliberately unstructured so cancellation of the caller
        // cannot shorten the cleanup window before the remote PID is known.
        return await Task {
            do {
                try await runWithDeadline(RemoteMoshManager.disconnectCleanupTimeout) {
                    await withTaskGroup(of: Void.self) { group in
                        for lease in leases {
                            group.addTask {
                                await lease.cleanup()
                            }
                        }
                    }
                }
                return true
            } catch {
                // Cleanup continues in its unstructured operation task, but the
                // disconnect path does not wait beyond this coordination bound.
                return false
            }
        }.value
    }

    private nonisolated static func disconnectSSHSession(
        _ activeSession: SSHSession?,
        timeout: Duration,
        logger: Logger
    ) async {
        guard let activeSession else { return }

        do {
            try await runWithDeadline(
                timeout,
                onTimeout: {
                    logger.warning("Timed out while disconnecting SSH session; aborting socket")
                    activeSession.abort()
                }
            ) {
                await activeSession.disconnect()
            }
        } catch SSHError.timeout {
            // The deadline callback already aborted the socket.
        } catch {
            activeSession.abort()
        }
    }

    func disconnectCloudflareTransport(reason: String) async {
        await SSHClient.disconnectCloudflareTransport(
            cloudflareTransportManager,
            reason: reason,
            logger: logger
        )
    }

    nonisolated static func disconnectCloudflareTransport(
        _ manager: CloudflareTransportManager,
        reason: String,
        logger: Logger
    ) async {
        await manager.disconnect()
        logger.debug("Cloudflare disconnect coordination completed (\(reason, privacy: .public))")
    }

    // MARK: - State

    var isConnected: Bool {
        get async {
            await session?.isConnected ?? false
        }
    }

    nonisolated static func runWithDeadline<T: Sendable>(
        _ timeout: Duration,
        onTimeout: @escaping @Sendable () -> Void = {},
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        do {
            return try await HardOperationDeadline.run(
                timeout: timeout,
                onTimeout: onTimeout,
                operation: operation
            )
        } catch is HardOperationDeadlineError {
            throw SSHError.timeout
        }
    }

    /// Allows slow large transfers while keeping one operation bounded.
    /// The timeout assumes at least 64 KiB/s and is capped at 24 hours.
    nonisolated static func streamTransferTimeout(for byteCount: UInt64) -> Duration {
        let secondsForBytes = byteCount / UInt64(64 * 1_024)
        let secondsWithSetup = secondsForBytes.addingReportingOverflow(120)
        let requestedSeconds = secondsWithSetup.overflow ? UInt64.max : secondsWithSetup.partialValue
        return .seconds(Int64(min(requestedSeconds, 86_400)))
    }
}
