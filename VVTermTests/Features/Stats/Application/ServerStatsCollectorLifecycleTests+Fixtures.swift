import Foundation
import XCTest
@testable import VVTerm

@MainActor
final class StatsTestGate<Value: Sendable> {
    private let ignoresCancellation: Bool
    private var continuation: CheckedContinuation<Value, Error>?
    private var started = false
    private var cancelled = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var cancellationWaiters: [CheckedContinuation<Void, Never>] = []

    init(ignoresCancellation: Bool = false) {
        self.ignoresCancellation = ignoresCancellation
    }

    func wait() async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                started = true
                startWaiters.forEach { $0.resume() }
                startWaiters.removeAll()
                if cancelled, !ignoresCancellation {
                    self.continuation = nil
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.recordCancellation()
            }
        }
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func waitUntilCancelled() async {
        guard !cancelled else { return }
        await withCheckedContinuation { continuation in
            cancellationWaiters.append(continuation)
        }
    }

    func succeed(with value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }

    private func recordCancellation() {
        guard !cancelled else { return }
        cancelled = true
        cancellationWaiters.forEach { $0.resume() }
        cancellationWaiters.removeAll()
        if !ignoresCancellation {
            continuation?.resume(throwing: CancellationError())
            continuation = nil
        }
    }
}

@MainActor
final class StatsTestEvent {
    private var count = 0
    private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func record() {
        count += 1
        let ready = waiters.filter { count >= $0.count }
        waiters.removeAll { count >= $0.count }
        ready.forEach { $0.continuation.resume() }
    }

    func wait(for expectedCount: Int = 1) async {
        guard count < expectedCount else { return }
        await withCheckedContinuation { continuation in
            waiters.append((expectedCount, continuation))
        }
    }

    var recordedCount: Int { count }
}

@MainActor
final class StatsTestTarget: ServerStatsCollectionTarget {
    let serverID: UUID

    init(serverID: UUID = UUID()) {
        self.serverID = serverID
    }
}

@MainActor
final class StatsTestConnection: ServerStatsConnectionReference {
    var identity: ServerStatsConnectionIdentity {
        ServerStatsConnectionIdentity(self)
    }
}

@MainActor
final class StatsTestApprovalReference: ServerStatsApprovalReference {
    let request: ServerStatsApprovalRequest

    init(request: ServerStatsApprovalRequest) {
        self.request = request
    }
}

@MainActor
final class StatsTestSession: ServerStatsCollectionSession {
    enum CollectionBehavior {
        case suspended(StatsTestGate<Void>)
        case collect(StatsTestGate<ServerStats>?)
    }

    let connectionIdentity: ServerStatsConnectionIdentity
    let ownership: ServerStatsClientOwnership
    let runStarted = StatsTestEvent()
    let runFinished = StatsTestEvent()
    let collectionStarted = StatsTestEvent()
    let disconnected = StatsTestEvent()
    var collectionBehavior: CollectionBehavior
    var collectionGate: StatsTestGate<ServerStats>?
    var dockerGate: StatsTestGate<DockerStats>?
    private(set) var disconnectCount = 0

    init(
        connection: StatsTestConnection,
        ownership: ServerStatsClientOwnership,
        collectionBehavior: CollectionBehavior
    ) {
        connectionIdentity = connection.identity
        self.ownership = ownership
        self.collectionBehavior = collectionBehavior
        if case .collect(let collectionGate) = collectionBehavior {
            self.collectionGate = collectionGate
        }
    }

    func runCollection(
        _ operation: @MainActor @Sendable @escaping () async throws -> Void
    ) async throws {
        runStarted.record()
        defer { runFinished.record() }
        switch collectionBehavior {
        case .suspended(let gate):
            _ = try await gate.wait()
        case .collect:
            try await operation()
        }
    }

    func disconnect() async {
        disconnectCount += 1
        disconnected.record()
    }

    func prepareIfNeeded() async -> ServerStatsCollectionPreparation? {
        nil
    }

    func collectStats(collectDocker: Bool) async throws -> ServerStats {
        collectionStarted.record()
        if let collectionGate {
            return try await collectionGate.wait()
        }
        return ServerStats()
    }

    func terminateProcess(_ process: VVTerm.ProcessInfo) async throws {}

    func loadProcesses(
        fallback: [VVTerm.ProcessInfo]
    ) async throws -> [VVTerm.ProcessInfo] {
        fallback
    }

    func loadDockerStats(fallback: DockerStats) async -> DockerStats {
        guard let dockerGate else { return fallback }
        return (try? await dockerGate.wait()) ?? fallback
    }

    func loadStorageHealth(for volume: VolumeInfo) async throws -> StorageHealthResult {
        .unavailable(.unsupported)
    }

    func performDockerAction(
        _ action: DockerContainerAction,
        on container: DockerContainer,
        fallback: DockerStats
    ) async throws -> DockerStats {
        fallback
    }
}

@MainActor
final class StatsTestSessionFactory {
    typealias Behavior = StatsTestSession.CollectionBehavior

    var behaviors: [Behavior]
    private(set) var ownedConnections: [StatsTestConnection] = []
    private(set) var sessions: [StatsTestSession] = []

    init(behaviors: [Behavior]) {
        self.behaviors = behaviors
    }

    func makeOwnedConnection() -> any ServerStatsConnectionReference {
        let connection = StatsTestConnection()
        ownedConnections.append(connection)
        return connection
    }

    func makeSession(
        target: any ServerStatsCollectionTarget,
        connection: any ServerStatsConnectionReference,
        ownership: ServerStatsClientOwnership
    ) throws -> any ServerStatsCollectionSession {
        guard let connection = connection as? StatsTestConnection else {
            throw StatsTestError.incompatibleConnection
        }
        let behavior = behaviors.isEmpty
            ? .suspended(StatsTestGate<Void>())
            : behaviors.removeFirst()
        let session = StatsTestSession(
            connection: connection,
            ownership: ownership,
            collectionBehavior: behavior
        )
        sessions.append(session)
        return session
    }
}

enum StatsTestError: Error {
    case incompatibleConnection
}

struct StatsExternalTestError: LocalizedError {
    var errorDescription: String? { "External stats failure." }
}
