import Combine
import Foundation
import os.log

/// Coordinates one stats collection attempt without owning transport details.
@MainActor
final class ServerStatsCollector: ObservableObject {
    @Published var stats = ServerStats()
    @Published var cpuHistory: [StatsPoint] = []
    @Published var memoryHistory: [StatsPoint] = []
    @Published var networkRxHistory: [StatsPoint] = []
    @Published var networkTxHistory: [StatsPoint] = []
    @Published var gpuUtilizationHistoryByDeviceID: [String: [StatsPoint]] = [:]
    @Published var dockerCPUHistory: [StatsPoint] = []
    @Published var dockerMemoryHistory: [StatsPoint] = []
    @Published private(set) var collectionState = ServerStatsCollectionState()

    let logger = Logger(subsystem: "app.vivy.vvterm", category: "Stats")
    private let dependencies: ServerStatsCollectorDependencies

    struct CollectionIdentity: Equatable {
        let serverID: UUID
        let connectionID: ServerStatsConnectionIdentity
        let ownership: ServerStatsClientOwnership
    }

    final class AttemptIdentity: Sendable {}

    @MainActor
    final class CollectionAttempt {
        let id: UUID
        let attemptIdentity = AttemptIdentity()
        let serverID: UUID
        let session: any ServerStatsCollectionSession
        let identity: CollectionIdentity
        var collectDocker: Bool
        var primaryTask: Task<Void, Never>?
        var operationTasks: [ObjectIdentifier: Task<Void, Never>] = [:]

        init(
            id: UUID,
            serverID: UUID,
            session: any ServerStatsCollectionSession,
            collectDocker: Bool
        ) {
            self.id = id
            self.serverID = serverID
            self.session = session
            self.identity = CollectionIdentity(
                serverID: serverID,
                connectionID: session.connectionIdentity,
                ownership: session.ownership
            )
            self.collectDocker = collectDocker
        }

        func cancelAllTasks() {
            primaryTask?.cancel()
            primaryTask = nil
            let tasks = Array(operationTasks.values)
            operationTasks.removeAll()
            tasks.forEach { $0.cancel() }
        }
    }

    @MainActor
    final class TrackedOperationResult<Output> {
        var value: Result<Output, Error>?

        #if compiler(<6.4)
        // Xcode 26.5 crashes while optimizing the isolated destructor of a
        // generic MainActor class. Xcode 27 fixes the compiler bug.
        @_optimize(none)
        deinit {}
        #endif
    }

    var activeAttempt: CollectionAttempt?
    var pendingApprovalReference: (any ServerStatsApprovalReference)?
    var cleanupTasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    var isCollecting: Bool { collectionState.isCollecting }
    var isDockerCollectionEnabled: Bool { activeAttempt?.collectDocker ?? false }

    var presentationSnapshot: ServerStatsPresentationSnapshot {
        ServerStatsPresentationSnapshot(
            stats: stats,
            cpuHistory: cpuHistory,
            memoryHistory: memoryHistory,
            gpuHistories: gpuUtilizationHistoryByDeviceID,
            networkRxHistory: networkRxHistory,
            networkTxHistory: networkTxHistory,
            dockerCPUHistory: dockerCPUHistory,
            dockerMemoryHistory: dockerMemoryHistory
        )
    }

    var approvalReferenceForPresentation: (any ServerStatsApprovalReference)? {
        pendingApprovalReference
    }

    let onSample: @MainActor (ServerStats, UUID) -> Void

    init(
        dependencies: ServerStatsCollectorDependencies,
        onSample: @escaping @MainActor (ServerStats, UUID) -> Void = { _, _ in }
    ) {
        self.onSample = onSample
        self.dependencies = dependencies
    }

    isolated deinit {
        activeAttempt?.primaryTask?.cancel()
        activeAttempt?.operationTasks.values.forEach { $0.cancel() }
        cleanupTasks.values.forEach { $0.cancel() }
    }

    // MARK: - Collection Control

    func startCollecting(
        for target: any ServerStatsCollectionTarget,
        using sharedConnection: (any ServerStatsConnectionReference)? = nil,
        collectDocker: Bool = false
    ) async {
        let ownership: ServerStatsClientOwnership = sharedConnection == nil
            ? .owned
            : .shared

        if sharedConnection == nil,
           let activeAttempt,
           activeAttempt.serverID == target.serverID,
           activeAttempt.identity.ownership == .owned {
            activeAttempt.collectDocker = collectDocker
            _ = collectionState.resume(attemptID: activeAttempt.id)
            return
        }

        let connection = sharedConnection ?? dependencies.makeOwnedConnection()
        let requestedIdentity = CollectionIdentity(
            serverID: target.serverID,
            connectionID: connection.identity,
            ownership: ownership
        )
        if let activeAttempt, activeAttempt.identity == requestedIdentity {
            activeAttempt.collectDocker = collectDocker
            _ = collectionState.resume(attemptID: activeAttempt.id)
            return
        }

        supersedeActiveAttempt()
        pendingApprovalReference = nil

        let attemptID = dependencies.makeAttemptID()
        collectionState.start(attemptID: attemptID)
        resetCollectionState()

        let session: any ServerStatsCollectionSession
        do {
            session = try dependencies.makeSession(target, connection, ownership)
        } catch let approval as ServerStatsApprovalRequired {
            requireApproval(attemptID: attemptID, reference: approval.reference)
            return
        } catch {
            _ = collectionState.finish(
                attemptID: attemptID,
                failure: .external(detail: error.localizedDescription)
            )
            return
        }

        let attempt = CollectionAttempt(
            id: attemptID,
            serverID: target.serverID,
            session: session,
            collectDocker: collectDocker
        )
        activeAttempt = attempt
        let attemptIdentity = attempt.attemptIdentity

        let collectConnection: @MainActor @Sendable () async throws -> Void = { [weak self] in
            guard self?.markCollectionConnected(
                attemptID: attemptID,
                attemptIdentity: attemptIdentity
            ) == true else { return }

            while !Task.isCancelled {
                guard self?.isCurrentCollectionAttempt(attemptIdentity) == true else { return }
                if self?.collectionState.isPolling == true {
                    await self?.collectStats(attemptIdentity: attemptIdentity)
                }
                try await self?.dependencies.waitForNextPoll()
            }
        }
        let task = Task(priority: .utility) { @MainActor [weak self, session] in
            do {
                try await session.runCollection(collectConnection)
                self?.finishCollection(
                    attemptID: attemptID,
                    attemptIdentity: attemptIdentity
                )
            } catch is CancellationError {
                // Stop and replacement already invalidated this attempt.
            } catch let approval as ServerStatsApprovalRequired {
                self?.requireApproval(
                    attemptID: attemptID,
                    attemptIdentity: attemptIdentity,
                    reference: approval.reference
                )
            } catch {
                self?.finishCollection(
                    attemptID: attemptID,
                    attemptIdentity: attemptIdentity,
                    failure: .external(detail: error.localizedDescription)
                )
            }
        }
        attempt.primaryTask = task
    }

    func pauseCollecting() {
        guard let activeAttempt else { return }
        _ = collectionState.pause(attemptID: activeAttempt.id)
    }

    func stopCollecting() {
        pendingApprovalReference = nil
        guard let attempt = activeAttempt else {
            collectionState.stop()
            return
        }

        activeAttempt = nil
        collectionState.stop()
        cancel(attempt)
    }

    func resolveSecurityApproval(
        _ request: ServerStatsApprovalRequest,
        failure: ServerStatsCollectionFailure? = nil
    ) {
        guard collectionState.resolveApproval(request, failure: failure) else { return }
        pendingApprovalReference = nil
    }

    // MARK: - User-Initiated Operations

    func terminateProcess(_ process: ProcessInfo) async throws {
        guard process.pid > 1 else {
            throw ProcessControlError.protectedProcess
        }
        let attempt = try requireActiveAttempt()
        let refresh: (
            stats: ServerStats?,
            failure: ServerStatsCollectionFailure?
        ) = try await performTrackedOperation(for: attempt) { session in
            try await session.terminateProcess(process)
            do {
                let stats = try await session.collectStats(
                    collectDocker: attempt.collectDocker
                )
                return (stats, nil)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return (nil, .external(detail: error.localizedDescription))
            }
        }
        if let collectedStats = refresh.stats {
            applyCollectedSnapshot(collectedStats)
        } else if let failure = refresh.failure {
            finishCollection(
                attemptID: attempt.id,
                attemptIdentity: attempt.attemptIdentity,
                failure: failure
            )
        }
    }

    func loadProcesses() async throws -> [ProcessInfo] {
        let attempt = try requireActiveAttempt()
        let fallback = stats.topProcesses
        return try await performTrackedOperation(for: attempt) { session in
            try await session.loadProcesses(fallback: fallback)
        }
    }

    func loadDockerStats() async throws -> DockerStats {
        let attempt = try requireActiveAttempt()
        let fallback = stats.docker
        let dockerStats = try await performTrackedOperation(for: attempt) { session in
            await session.loadDockerStats(fallback: fallback)
        }
        stats.docker = dockerStats
        return dockerStats
    }

    func loadStorageHealth(for volume: VolumeInfo) async throws -> StorageHealthResult {
        let attempt = try requireActiveAttempt()
        guard let currentVolume = VolumeVisibilityPolicy.normalized(stats.volumes)
            .first(where: { $0.identity == volume.identity }) else {
            return .unavailable(.unmapped)
        }
        return try await performTrackedOperation(for: attempt) { session in
            try await session.loadStorageHealth(for: currentVolume)
        }
    }

    func performDockerAction(
        _ action: DockerContainerAction,
        on container: DockerContainer
    ) async throws -> DockerStats {
        let attempt = try requireActiveAttempt()
        let fallback = stats.docker
        let dockerStats = try await performTrackedOperation(for: attempt) { session in
            try await session.performDockerAction(
                action,
                on: container,
                fallback: fallback
            )
        }
        stats.docker = dockerStats
        return dockerStats
    }

    // MARK: - Attempt Ownership

    private func requireActiveAttempt() throws -> CollectionAttempt {
        guard let activeAttempt else { throw ProcessControlError.notConnected }
        return activeAttempt
    }

    func markCollectionConnected(
        attemptID: UUID,
        attemptIdentity: AttemptIdentity
    ) -> Bool {
        guard currentCollectionAttempt(attemptIdentity) != nil else { return false }
        return collectionState.markConnected(attemptID: attemptID)
    }

    func finishCollection(
        attemptID: UUID,
        attemptIdentity: AttemptIdentity,
        failure: ServerStatsCollectionFailure? = nil
    ) {
        guard let attempt = currentCollectionAttempt(attemptIdentity),
              collectionState.finish(attemptID: attemptID, failure: failure) else { return }
        activeAttempt = nil
        cancel(attempt)
    }

    func requireApproval(
        attemptID: UUID,
        attemptIdentity: AttemptIdentity? = nil,
        reference: any ServerStatsApprovalReference
    ) {
        if let attemptIdentity,
           currentCollectionAttempt(attemptIdentity) == nil {
            return
        }
        guard collectionState.requireApproval(
            attemptID: attemptID,
            request: reference.request
        ) else { return }
        let attempt = attemptIdentity.flatMap(currentCollectionAttempt)
        activeAttempt = nil
        if let attempt {
            cancel(attempt)
        }
        pendingApprovalReference = reference
    }
}
