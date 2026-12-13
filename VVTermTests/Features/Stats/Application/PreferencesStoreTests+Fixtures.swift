import XCTest
@testable import VVTerm

@MainActor
final class StatsPreferencesCloudStub: StatsPreferencesCloudClient {
    var result: StatsPreferences?
    private(set) var syncCallCount = 0
    var onSync: (() -> Void)?
    var syncHandler: ((StatsPreferences) async throws -> StatsPreferences)?

    func syncStatsPreferences(
        _ localPreferences: StatsPreferences
    ) async throws -> StatsPreferences {
        syncCallCount += 1
        onSync?()
        if let syncHandler {
            return try await syncHandler(localPreferences)
        }
        return result ?? localPreferences
    }
}

@MainActor
final class StatsPreferencesMutationQueueSpy: StatsPreferencesMutationQueue {
    private(set) var enqueuedPreferences: [StatsPreferences] = []
    private(set) var drainCount = 0
    var onEnqueue: (() -> Void)?
    var onDrain: (() -> Void)?
    var enqueueError: Error?

    func enqueueStatsPreferencesUpsert(_ preferences: StatsPreferences) throws {
        onEnqueue?()
        if let enqueueError { throw enqueueError }
        enqueuedPreferences.append(preferences)
    }

    func drainPendingMutations() async {
        drainCount += 1
        onDrain?()
    }
}

enum StatsPreferencesMutationQueueTestError: Error {
    case rejected
}

@MainActor
final class StatsPreferencesSyncLifecycleStub: StatsPreferencesSyncLifecycle {
    private var observers: [UUID: (CloudKitSyncLifecycleEvent) -> Void] = [:]
    private(set) var removedObserverIDs: [UUID] = []
    var onRemove: (() -> Void)?

    func observe(
        _ observer: @escaping (CloudKitSyncLifecycleEvent) -> Void
    ) -> UUID {
        let id = UUID()
        observers[id] = observer
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
        removedObserverIDs.append(id)
        onRemove?()
    }

    func publish(_ event: CloudKitSyncLifecycleEvent) {
        for observer in observers.values {
            observer(event)
        }
    }
}

@MainActor
final class StatsPreferencesDebounceGate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    var onWait: (() -> Void)?
    var onCancel: (() -> Void)?

    func wait() async throws {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                continuations.append(continuation)
                onWait?()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.onCancel?()
            }
        }
    }

    func releaseAll() {
        let pending = continuations
        continuations.removeAll()
        pending.forEach { $0.resume() }
    }
}

@MainActor
final class StatsPreferencesCloudGate {
    private var continuation: CheckedContinuation<StatsPreferences, Never>?
    var onWait: (() -> Void)?
    var onCancel: (() -> Void)?

    func wait(_ localPreferences: StatsPreferences) async throws -> StatsPreferences {
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                onWait?()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.onCancel?()
            }
        }
    }

    func resolve(_ preferences: StatsPreferences) {
        continuation?.resume(returning: preferences)
        continuation = nil
    }
}

@MainActor
final class StatsPreferencesResolutionSourceStub: StatsPreferencesResolutionSource {
    private var observers: [UUID: (StatsPreferences) -> Void] = [:]
    private(set) var removedObserverIDs: [UUID] = []
    var onRemove: (() -> Void)?

    func observeStatsPreferences(
        _ observer: @escaping (StatsPreferences) -> Void
    ) -> UUID {
        let id = UUID()
        observers[id] = observer
        return id
    }

    func removeStatsPreferencesObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
        removedObserverIDs.append(id)
        onRemove?()
    }

    func publish(_ preferences: StatsPreferences) {
        for observer in observers.values {
            observer(preferences)
        }
    }
}

@MainActor
final class StatsPreferencesStoreSpy: StatsPreferencesPersisting {
    private let initialPreferences: StatsPreferences
    private(set) var savedPreferences: [StatsPreferences] = []

    init(initialPreferences: StatsPreferences) {
        self.initialPreferences = initialPreferences
    }

    func loadPreferences(defaultWriterID: String) -> StatsPreferences {
        initialPreferences
    }

    func savePreferences(_ preferences: StatsPreferences) {
        savedPreferences.append(preferences)
    }
}
