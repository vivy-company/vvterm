import Foundation
import Darwin
import os.log
import MoshCore
import MoshBootstrap

// MARK: - SSH Client using libssh2

actor SSHClient {
    struct ConnectingState {
        let id: UUID
        let key: String
        let task: Task<SSHSession, Error>
        var pendingSession: SSHSession?
        let startupTrace: SSHStartupTrace
    }

    struct ConnectedState {
        let id: UUID
        let key: String
        var server: Server
        let session: SSHSession
        let environmentCoordinator: RemoteEnvironmentCoordinator
        var remoteTerminalType: RemoteTerminalType?
        let startupTrace: SSHStartupTrace
    }

    struct AbortedState {
        let operationID: UUID?
        let session: SSHSession?
        let connectTask: Task<SSHSession, Error>?
    }

    struct DisconnectOperation {
        let id: UUID
        let task: Task<Void, Never>
    }

    enum Lifecycle {
        case disconnected
        case connecting(ConnectingState)
        case connected(ConnectedState)
        case disconnecting(DisconnectOperation)
        case failed
        case aborted(AbortedState)
    }

    let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "VVTerm", category: "SSH")
    var keepAliveTask: Task<Void, Never>?
    var lifecycle: Lifecycle = .disconnected
    var moshRuntimeGeneration = UUID()
    var rexShells: [UUID: RexTerminalRuntime] = [:]
    var moshShells: [UUID: MoshShellRuntime] = [:]
    var pendingMoshServerLeases: [UUID: RemoteMoshServerLease] = [:]
    let cloudflareTransportManager = CloudflareTransportManager()
    let moshStartupTimeout: Duration = .seconds(8)
    let connectTimeout: Duration
    let disconnectTimeout: Duration = .seconds(4)
    let execTimeout: Duration = .seconds(20)
    let uploadTimeout: Duration = .seconds(60)
    let runtimeSettings: @Sendable () -> SSHRuntimeSettings
    let keyExchangeWarnings: SSHKeyExchangeWarnings
    let hostKeyVerifier: any SSHHostKeyVerifying
    let moshBootstrap: any SSHMoshBootstrapping

    init(
        connectTimeout: Duration = .seconds(30),
        runtimeSettings: @escaping @Sendable () -> SSHRuntimeSettings,
        keyExchangeWarnings: SSHKeyExchangeWarnings = SSHKeyExchangeWarnings(),
        hostKeyVerifier: any SSHHostKeyVerifying,
        moshBootstrap: any SSHMoshBootstrapping
    ) {
        self.connectTimeout = connectTimeout
        self.keyExchangeWarnings = keyExchangeWarnings
        self.runtimeSettings = runtimeSettings
        self.hostKeyVerifier = hostKeyVerifier
        self.moshBootstrap = moshBootstrap
    }

    #if DEBUG
    func runtimeSettingsForTesting() -> SSHRuntimeSettings {
        runtimeSettings()
    }

    func hostKeyDecisionForTesting(
        _ candidate: SSHHostKeyCandidate
    ) -> SSHHostKeyVerificationDecision {
        hostKeyVerifier.verify(candidate)
    }

    func bootstrapMoshForTesting(
        execute: @escaping SSHMoshCommandExecutor
    ) async throws -> MoshServerConnectInfo {
        try await moshBootstrap.bootstrapConnectInfo(
            terminalType: .xterm256Color,
            startCommand: nil,
            portRange: 60_001...61_000,
            execute: execute
        )
    }

    func terminateMoshForTesting(
        pid: Int32,
        execute: @escaping SSHMoshCommandExecutor
    ) async {
        await moshBootstrap.terminateMoshServer(pid: pid, execute: execute)
    }
    #endif

    /// Check if the client has been aborted
    var isAborted: Bool {
        switch lifecycle {
        case .aborted, .disconnecting:
            return true
        case .disconnected, .connecting, .connected, .failed:
            return false
        }
    }

    var lifecyclePhase: LifecyclePhase {
        switch lifecycle {
        case .disconnected:
            return .disconnected
        case .connecting:
            return .connecting
        case .connected:
            return .connected
        case .disconnecting:
            return .disconnecting
        case .failed:
            return .failed
        case .aborted:
            return .aborted
        }
    }

    var session: SSHSession? {
        guard case .connected(let state) = lifecycle else { return nil }
        return state.session
    }

    var connectedServer: Server? {
        guard case .connected(let state) = lifecycle else { return nil }
        return state.server
    }

    var startupTrace: SSHStartupTrace? {
        switch lifecycle {
        case .connecting(let state):
            return state.startupTrace
        case .connected(let state):
            return state.startupTrace
        case .disconnected, .disconnecting, .failed, .aborted:
            return nil
        }
    }

    func probeLiveTransport(
        shellId: UUID,
        transport: ShellTransport
    ) async -> Bool {
        if transport == .rex { return await rexShells[shellId]?.probe() ?? false }
        if transport == .mosh {
            guard let runtime = moshShells[shellId] else { return false }
            if case .running = await runtime.session.state {
                return true
            }
            return false
        }

        guard let session else { return false }
        let marker = "__VVTERM_WAKE_PROBE_\(UUID().uuidString)__"
        do {
            let output = try await HardOperationDeadline.run(
                timeout: .seconds(3),
                onTimeout: { session.abort() },
                operation: { try await session.execute("echo \(marker)") }
            )
            return output.contains(marker)
        } catch {
            return false
        }
    }

    /// Interrupts an active or pending transport before bounded cleanup starts.
    func abortConnection() {
        moshRuntimeGeneration = UUID()
        switch lifecycle {
        case .connecting(let state):
            state.task.cancel()
            state.pendingSession?.abort()
            lifecycle = .aborted(
                AbortedState(
                    operationID: state.id,
                    session: state.pendingSession,
                    connectTask: state.task
                )
            )
        case .connected(let state):
            Task { await state.environmentCoordinator.cancel() }
            state.session.abort()
            lifecycle = .aborted(
                AbortedState(operationID: state.id, session: state.session, connectTask: nil)
            )
        case .disconnecting:
            break
        case .disconnected, .failed, .aborted:
            lifecycle = .aborted(
                AbortedState(operationID: nil, session: nil, connectTask: nil)
            )
        }
    }

    // MARK: - Connection

    func connect(to server: Server, credentials: ServerCredentials,
                 preferredPlatform: RemotePlatform? = nil) async throws -> SSHSession {
        guard server.connectionMode != .rex else { throw RexConnectionError.unsupported }
        let key = connectionKey(for: server)

        connectionPreparation: while true {
            try Task.checkCancellation()

            switch lifecycle {
            case .disconnecting(let operation):
                await operation.task.value

            case .aborted(let state) where state.session != nil || state.connectTask != nil:
                await disconnect()

            case .connected(let state):
                let transportIsConnected = await state.session.isConnected
                guard case .connected(let currentState) = lifecycle,
                      currentState.id == state.id,
                      currentState.session === state.session else {
                    continue
                }

                switch SSHConnectedSessionPolicy.action(
                    existingConnectionKey: state.key,
                    requestedConnectionKey: key,
                    transportIsConnected: transportIsConnected
                ) {
                case .reuse:
                    var updatedState = currentState
                    updatedState.server = server
                    lifecycle = .connected(updatedState)
                    return updatedState.session

                case .recover:
                    state.session.abort()
                    lifecycle = .aborted(
                        AbortedState(operationID: state.id, session: state.session, connectTask: nil)
                    )
                    await disconnect()

                case .reject:
                    throw SSHError.connectionFailed("SSH client already connected")
                }

            case .connecting(let state) where state.key == key:
                return try await resolveConnection(
                    operationID: state.id,
                    key: key,
                    server: server,
                    preferredPlatform: preferredPlatform,
                    task: state.task
                )

            case .connecting:
                throw SSHError.connectionFailed("SSH client already connected")

            case .disconnected, .failed, .aborted:
                break connectionPreparation
            }
        }

        let startupTrace = SSHStartupTrace(logger: logger)
        let operationID = UUID()
        let task = Task {
            try await performConnectionAttempt(
                operationID: operationID,
                server: server,
                credentials: credentials,
                startupTrace: startupTrace
            )
        }
        lifecycle = .connecting(
            ConnectingState(
                id: operationID,
                key: key,
                task: task,
                pendingSession: nil,
                startupTrace: startupTrace
            )
        )
        return try await resolveConnection(
            operationID: operationID,
            key: key,
            server: server,
            preferredPlatform: preferredPlatform,
            task: task
        )
    }

    private func connectionKey(for server: Server) -> String {
        "\(server.host):\(server.port):\(server.username):\(server.connectionMode):\(server.authMethod):\(server.cloudflareAccessMode?.rawValue ?? "none"):\(server.cloudflareTeamDomainOverride ?? "")"
    }
}
