import Foundation
import os.log

@MainActor
struct ServerRemoteSyncCoordinatorDependencies {
    let stateStore: ServerStateStore
    let remoteRepository: any ServerRemoteRepository
    let syncRepository: any ServerSyncRepository
    let credentialRepository: any ServerManagerCredentialRepository
    let knownHosts: any ServerKnownHostRepository
    let didDeleteServerLocalData: (UUID) -> Void
    let isRemoteSchemaError: (Error) -> Bool
    let now: () -> Date
    let makeID: () -> UUID
}

@MainActor
final class ServerRemoteSyncCoordinator {
    nonisolated final class LoadGeneration: Sendable {}

    nonisolated struct ActiveLoad: Sendable {
        let operationID: UUID
        let generation: LoadGeneration
        let task: Task<Void, Never>
    }

    struct FullFetchBackfillResult {
        let changes: ServerRemoteChanges
        let canReplaceLocalState: Bool
    }

    let dependencies: ServerRemoteSyncCoordinatorDependencies
    let stateStore: ServerStateStore
    let logger = Logger(
        subsystem: "app.vivy.VVTerm",
        category: "ServerRemoteSyncCoordinator"
    )
    var activeLoad: ActiveLoad?
    var activeRecovery: LoadGeneration?
    private var startupTask: Task<Void, Never>?
    var scheduledMutationDrainTask: Task<Void, Never>?
    var scheduledMutationDrainRequested = false

    init(dependencies: ServerRemoteSyncCoordinatorDependencies) {
        self.dependencies = dependencies
        stateStore = dependencies.stateStore
    }

    deinit {
        startupTask?.cancel()
        activeLoad?.task.cancel()
        scheduledMutationDrainTask?.cancel()
    }

    func startAutomaticLoad() {
        guard startupTask == nil else { return }

        let stateStore = dependencies.stateStore
        let syncRepository = dependencies.syncRepository
        startupTask = Task { [weak self, stateStore, syncRepository] in
            let mutationRecovery = self?.recoverPendingServerDataMutation()
            if case .pending? = mutationRecovery {
                return
            }
            if mutationRecovery == .complete, stateStore.isSyncEnabled {
                await syncRepository.drainPendingMutations()
            }
            guard !Task.isCancelled else { return }
            self?.beginLoadingIfNeeded()
        }
    }

    func loadData() async {
        guard let task = beginLoadingIfNeeded() else { return }
        await task.value
    }

    /// A notification must not be satisfied by a read that started before it arrived.
    func refreshCloudData() async {
        if let activeLoad { await activeLoad.task.value }
        guard !Task.isCancelled else { return }
        await loadData()
    }

    func handleSyncDisabled() {
        startupTask?.cancel()
        startupTask = nil
        activeRecovery = nil
        invalidateActiveLoad()
        stateStore.createInitialWorkspaceForLocalUseIfNeeded()
        stateStore.refreshFreePlanGeneration(persistCurrentIfNeeded: true)
    }

    func drainPendingMutations() async {
        guard stateStore.isSyncEnabled, !stateStore.hasPendingServerDataMutation else { return }
        await dependencies.syncRepository.drainPendingMutations()
    }

    func schedulePendingMutationDrain() {
        scheduledMutationDrainRequested = true
        guard scheduledMutationDrainTask == nil else { return }

        let stateStore = dependencies.stateStore
        let syncRepository = dependencies.syncRepository
        scheduledMutationDrainTask = Task { [weak self, stateStore, syncRepository] in
            while !Task.isCancelled {
                guard self?.consumeScheduledMutationDrainRequest() == true else { return }
                guard stateStore.isSyncEnabled,
                      !stateStore.hasPendingServerDataMutation else { continue }
                await syncRepository.drainPendingMutations()
            }
        }
    }

    func removeKnownHostIfUnused(
        for server: Server,
        excluding deletedServerIDs: Set<UUID> = []
    ) {
        let isStillUsed = stateStore.servers.contains {
            !deletedServerIDs.contains($0.id)
                && $0.id != server.id
                && $0.host == server.host
                && $0.port == server.port
        }
        guard !isStillUsed else { return }
        dependencies.knownHosts.remove(host: server.host, port: server.port)
    }
}
