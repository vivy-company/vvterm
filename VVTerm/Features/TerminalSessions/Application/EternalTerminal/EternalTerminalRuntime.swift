import Foundation
import os.log

nonisolated enum EternalTerminalStatePolicy {
    static func connectionState(
        for state: EternalTerminalSessionState,
        host: String,
        port: Int
    ) -> ConnectionState? {
        switch state {
        case .idle:
            return nil
        case .bootstrapping, .connecting:
            return .connecting
        case .connected:
            return .connected
        case .disconnected, .reconnecting:
            // swift-et owns recovery. Publishing `.disconnected` here would make
            // VVTerm replace a session that is already reconnecting itself.
            return .reconnecting(attempt: 1)
        case .failed(let error):
            return .failed(.eternalTerminal(
                failure: error,
                host: host,
                port: port
            ))
        case .sessionEnded, .closed:
            return .disconnected
        }
    }
}

nonisolated enum EternalTerminalStartupCommand {
    static func remoteScriptPath(token: UUID) -> String {
        "/tmp/vvterm-et-start-\(token.uuidString.lowercased()).sh"
    }

    static func script(
        for plan: TerminalShellStartupPlan,
        remotePath: String
    ) -> String? {
        guard let command = plan.command else { return nil }
        return """
        rm -f -- \(RemoteTerminalBootstrap.shellQuoted(remotePath))
        \(command)
        """
    }

    static func invocation(remotePath: String) -> String {
        "exec /bin/sh \(RemoteTerminalBootstrap.shellQuoted(remotePath))"
    }
}

nonisolated enum EternalTerminalResumePolicy {
    static func shouldDiscardCredentials(
        after failure: EternalTerminalSessionFailure
    ) -> Bool {
        return switch failure {
        case .invalidKey, .sessionUnrecoverable:
            true
        case .resumeState(_, let discardStoredState):
            discardStoredState
        case .bootstrapSSH, .bootstrapResponse, .malformedBootstrapCredentials,
             .transport, .protocolMismatch, .disconnectedBufferFull,
             .connectionInProgress, .connectionClosed, .applicationSuspended, .client, .unknown:
            false
        }
    }
}

nonisolated struct EternalTerminalRecoveryProbe {
    private enum State: Equatable, Sendable {
        case idle
        case pending(UUID)
        case completed(UUID)
    }

    private var state = State.idle

    mutating func begin() -> UUID {
        let id = UUID()
        state = .pending(id)
        return id
    }

    var pendingID: UUID? {
        guard case .pending(let id) = state else { return nil }
        return id
    }

    mutating func recordConnected(eventProbeID: UUID?) {
        guard case .pending(let pendingID) = state,
              eventProbeID == pendingID else { return }
        state = .completed(pendingID)
    }

    func didComplete(_ id: UUID) -> Bool {
        state == .completed(id)
    }

    mutating func reset() {
        state = .idle
    }
}

@MainActor
struct EternalTerminalRuntimeOwnerAccess {
    let isCurrent: @MainActor @Sendable (_ paneId: UUID, _ runtimeToken: UUID) -> Bool
    let startupPlan: @MainActor @Sendable (
        _ paneId: UUID,
        _ serverId: UUID,
        _ client: SSHClient,
        _ runtimeToken: UUID
    ) async throws -> TerminalShellStartupPlan
    let resumeContext: @MainActor @Sendable (UUID) -> RemoteSessionLifecycleContext?
    let setResumeContext: @MainActor @Sendable (UUID, RemoteSessionLifecycleContext?) -> Void
    let startupActionReplayPending: @MainActor @Sendable (UUID) -> Bool
    let setStartupActionReplayPending: @MainActor @Sendable (UUID, Bool) -> Void
    let remoteSessionAttached: @MainActor @Sendable (UUID) -> Void
    let updateConnectionState: @MainActor @Sendable (UUID, ConnectionState) -> Void
    let markEternalTerminalTransport: @MainActor @Sendable (UUID) -> Void
    let handleShellEnd: @MainActor @Sendable (UUID, UUID, TerminalShellEndReason) -> Void
    let unregister: @MainActor @Sendable (UUID, UUID) async -> Void
}

@MainActor
final class EternalTerminalRuntime {
    struct ConnectedStateWork {
        let recoveryProbeID: UUID?
        let cols: Int
        let rows: Int
        let pixelSize: TerminalPixelSize?
    }

    let paneId: UUID
    let identityToken = UUID()

    let server: Server
    private let sessionRequest: EternalTerminalSessionRequest
    let dependencies: EternalTerminalRuntimeDependencies
    let ownerAccess: EternalTerminalRuntimeOwnerAccess
    var session: (any EternalTerminalSession)?
    weak var outputSink: (any TerminalOutputSink)?
    var outputTask: Task<Void, Never>?
    var stateTask: Task<Void, Never>?
    var connectTask: Task<Void, Never>?
    var connectAttemptID: UUID?
    var networkRecoveryProbe = EternalTerminalRecoveryProbe()
    var startupApplied = false
    var standaloneStartupActionAwaitingExit = false
    var remoteSessionLifecycle: RemoteSessionLifecycleContext?
    var remoteSessionLifecycleParser: RemoteSessionLifecycleStreamParser?
    var lastTerminalSize: (cols: Int, rows: Int, pixels: TerminalPixelSize?) = (0, 0, nil)
    let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "VVTerm",
        category: "EternalTerminal"
    )

    init(
        paneId: UUID,
        server: Server,
        credentials: ServerCredentials,
        ownerAccess: EternalTerminalRuntimeOwnerAccess,
        dependencies: EternalTerminalRuntimeDependencies
    ) {
        self.paneId = paneId
        self.server = server
        self.ownerAccess = ownerAccess
        self.dependencies = dependencies
        sessionRequest = EternalTerminalSessionRequest(
            paneId: paneId,
            server: server,
            credentials: credentials
        )
    }

    var isStartInFlight: Bool { connectTask != nil }

    var isCurrentOwner: Bool {
        ownerAccess.isCurrent(paneId, identityToken)
    }

    func abortConnection() {
        outputSink = nil
        networkRecoveryProbe.reset()
        if let session = detachActiveSession() {
            Task { await session.close() }
        }
    }

    func attach(to outputSink: any TerminalOutputSink) {
        self.outputSink = outputSink
    }

    func startIfNeeded() {
        guard connectTask == nil, stateTask == nil else { return }

        let attemptID = UUID()
        let paneId = paneId
        let serverId = server.id
        let host = server.host
        let port = server.eternalTerminalPort
        let runtimeToken = identityToken
        let sessionRequest = sessionRequest
        let dependencies = dependencies
        let ownerAccess = ownerAccess

        connectAttemptID = attemptID
        connectTask = Task { [weak self] in
            do {
                let prepared = try await dependencies.sessionPreparer.prepareSession(
                    request: sessionRequest,
                    startupPlanProvider: { client in
                        try await ownerAccess.startupPlan(
                            paneId,
                            serverId,
                            client,
                            runtimeToken
                        )
                    },
                    isCurrentOwner: {
                        ownerAccess.isCurrent(paneId, runtimeToken)
                    }
                )
                guard !Task.isCancelled,
                      self?.acceptPreparedSession(
                        prepared,
                        attemptID: attemptID,
                        host: host,
                        port: port
                      ) == true else {
                    await prepared.session.close()
                    return
                }
                try await prepared.session.connect()
                guard ownerAccess.isCurrent(paneId, runtimeToken),
                      self?.ownsConnectAttempt(
                        attemptID
                      ) == true else { return }
                try? await prepared.session.persistCheckpoint {
                    ownerAccess.isCurrent(paneId, runtimeToken)
                }
            } catch is CancellationError {
                // The accepted session is closed by the owner that detached it.
            } catch {
                self?.publishFailure(
                    error,
                    forConnectAttempt: attemptID,
                    host: host,
                    port: port
                )
            }
            self?.finishConnectAttempt(attemptID)
        }

        ownerAccess.markEternalTerminalTransport(paneId)
    }

    func send(_ data: Data) {
        guard let session else { return }
        Task(priority: .userInitiated) { [logger] in
            do {
                try await session.send(data)
            } catch {
                logger.warning("Failed to send ET input: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func withBootstrapSSHClient<Result: Sendable>(
        _ operation: @Sendable (SSHClient) async throws -> Result
    ) async throws -> Result {
        guard let session else { throw EternalTerminalSessionFailure.connectionClosed }
        return try await session.withBootstrapSSHClient(operation)
    }

    func killManagedRemoteSession(_ identifier: RemoteSessionIdentifier) async {
        do {
            try await withBootstrapSSHClient { [dependencies] client in
                await dependencies.killRemoteSession(identifier, using: client)
            }
        } catch {
            logger.warning("Failed to clean up ET remote session: \(error.localizedDescription, privacy: .public)")
        }
    }

    func resize(cols: Int, rows: Int, pixelSize: TerminalPixelSize?) {
        guard cols > 0, rows > 0 else { return }
        guard cols != lastTerminalSize.cols
                || rows != lastTerminalSize.rows
                || pixelSize != lastTerminalSize.pixels else { return }
        lastTerminalSize = (cols, rows, pixelSize)
        guard let session else { return }
        Task(priority: .userInitiated) { [logger] in
            do {
                try await session.resize(
                    rows: rows,
                    cols: cols,
                    pixelWidth: pixelSize?.width,
                    pixelHeight: pixelSize?.height
                )
            } catch {
                logger.debug("Failed to send ET terminal size: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func beginNetworkRecoveryProbe() async -> UUID? {
        guard let session,
              isCurrentOwner else {
            return nil
        }
        let probeID = networkRecoveryProbe.begin()
        await session.notifyNetworkPathChanged()
        guard isCurrentOwner else {
            return nil
        }
        return probeID
    }

    func notifyNetworkPathChanged() async {
        await session?.notifyNetworkPathChanged()
    }

    func completedNetworkRecoveryProbe(_ probeID: UUID) -> Bool {
        isCurrentOwner && networkRecoveryProbe.didComplete(probeID)
    }
}
