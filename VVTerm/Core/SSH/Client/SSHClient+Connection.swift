import Foundation
import Darwin
import os.log
import MoshCore
import MoshBootstrap

extension SSHClient {
    func performConnectionAttempt(
        operationID: UUID,
        server: Server,
        credentials: ServerCredentials,
        startupTrace: SSHStartupTrace
    ) async throws -> SSHSession {
        logger.info(
            "Connecting to \(server.host, privacy: .private(mask: .hash)):\(server.port, privacy: .private(mask: .hash)) [mode: \(server.connectionMode.rawValue, privacy: .public)]"
        )
        logger.info("Auth method: \(String(describing: server.authMethod)), password present: \(credentials.password != nil)")
        let transportToken = startupTrace.begin(.transportPreparation)

        var dialHost = server.host
        var dialPort = server.port

        if server.connectionMode == .cloudflare {
            let localPort = try await cloudflareTransportManager.connect(
                server: server,
                credentials: credentials
            )
            dialHost = "127.0.0.1"
            dialPort = Int(localPort)
            logger.info("Using Cloudflare local tunnel endpoint \(dialHost):\(dialPort)")
        } else {
            await disconnectCloudflareTransport(reason: "pre-connect cleanup")
        }

        guard case .connecting(let currentState) = lifecycle,
              currentState.id == operationID,
              !Task.isCancelled else {
            if shouldCleanupConnectionTransport(for: operationID) {
                await disconnectCloudflareTransport(reason: "cancelled transport preparation")
            }
            throw CancellationError()
        }
        startupTrace.end(transportToken, detail: server.connectionMode.rawValue)

        let settings = runtimeSettings()
        let config = SSHSessionConfig(
            host: server.host,
            port: server.port,
            dialHost: dialHost,
            dialPort: dialPort,
            hostKeyHost: server.host,
            hostKeyPort: server.port,
            username: server.username,
            connectionMode: server.connectionMode,
            authMethod: server.authMethod,
            credentials: credentials,
            keyExchange: settings.keyExchange,
            keepAlive: settings.keepAlive
        )
        let pendingSession = SSHSession(
            config: config,
            keyExchangeWarnings: keyExchangeWarnings,
            hostKeyVerifier: hostKeyVerifier,
            startupTrace: startupTrace
        )

        guard case .connecting(var connectingState) = lifecycle,
              connectingState.id == operationID else {
            pendingSession.abort()
            throw CancellationError()
        }
        connectingState.pendingSession = pendingSession
        lifecycle = .connecting(connectingState)

        do {
            try await HardOperationDeadline.run(
                timeout: connectTimeout,
                onTimeout: {
                    startupTrace.recordOnce(
                        .connectionDeadline,
                        outcome: "timeout"
                    )
                    pendingSession.abort()
                }
            ) {
                try await pendingSession.connect()
            }
            try Task.checkCancellation()
            return pendingSession
        } catch {
            pendingSession.abort()
            Task.detached(priority: .utility) {
                await pendingSession.disconnect()
            }
            if error is HardOperationDeadlineError {
                throw SSHError.timeout
            }
            throw error
        }
    }

    func resolveConnection(
        operationID: UUID,
        key: String,
        server: Server,
        preferredPlatform: RemotePlatform?,
        task: Task<SSHSession, Error>
    ) async throws -> SSHSession {
        do {
            let connectedSession = try await task.value
            guard !Task.isCancelled, !task.isCancelled else {
                connectedSession.abort()
                await connectedSession.disconnect()
                if case .connecting(let state) = lifecycle, state.id == operationID {
                    lifecycle = .aborted(AbortedState(
                        operationID: operationID,
                        session: connectedSession,
                        connectTask: nil
                    ))
                }
                if shouldCleanupConnectionTransport(for: operationID) {
                    await disconnectCloudflareTransport(reason: "connect cancellation")
                }
                throw CancellationError()
            }

            switch lifecycle {
            case .connecting(let state) where state.id == operationID:
                lifecycle = .connected(
                    ConnectedState(
                        id: operationID,
                        key: key,
                        server: server,
                        session: connectedSession,
                        environmentCoordinator: RemoteEnvironmentCoordinator(execute: { command, timeout in
                            try await SSHClient.runWithDeadline(timeout ?? RemoteEnvironmentResolver.probeTimeout) {
                                try Task.checkCancellation()
                                return try await connectedSession.execute(
                                    command,
                                    maxOutputBytes: RemoteEnvironmentResolver.maximumProbeOutputBytes
                                )
                            }
                        }, trace: state.startupTrace, preferredPlatform: preferredPlatform),
                        remoteTerminalType: nil,
                        startupTrace: state.startupTrace
                    )
                )
                startKeepAlive(policy: connectedSession.config.keepAlive)
                logger.info("Connected to \(server.host, privacy: .private(mask: .hash))")
                return connectedSession
            case .connected(var state)
                where state.id == operationID && state.session === connectedSession:
                state.server = server
                lifecycle = .connected(state)
                return connectedSession
            default:
                connectedSession.abort()
                await connectedSession.disconnect()
                if shouldCleanupConnectionTransport(for: operationID) {
                    await disconnectCloudflareTransport(reason: "stale connect completion")
                }
                throw CancellationError()
            }
        } catch {
            let ownsFailure: Bool
            if case .connecting(let state) = lifecycle, state.id == operationID {
                ownsFailure = true
            } else {
                ownsFailure = false
            }
            if shouldCleanupConnectionTransport(for: operationID) {
                await disconnectCloudflareTransport(reason: "connect failure")
            }
            if ownsFailure,
               case .connecting(let state) = lifecycle,
               state.id == operationID {
                lifecycle = .failed
            }
            if server.connectionMode == .cloudflare,
               case SSHError.connectionFailed(let message) = error,
               message.contains("SSH handshake failed: -13") {
                throw SSHError.cloudflareTunnelFailed(
                    String(
                        localized: "Cloudflare tunnel connected, but SSH handshake was closed by the upstream target. Verify Access policy and service token scope."
                    )
                )
            }
            throw error
        }
    }

    private func shouldCleanupConnectionTransport(for operationID: UUID) -> Bool {
        switch lifecycle {
        case .connecting(let state):
            return state.id == operationID
        case .connected(let state):
            return state.id == operationID
        case .aborted(let state):
            return state.operationID == operationID
        case .disconnected, .disconnecting, .failed:
            return true
        }
    }
}
