import Foundation
import MoshBootstrap
import os

actor RemoteMoshServerLease {
    typealias Terminate = @Sendable (Int32) async -> Void

    private enum State {
        case bootstrapping
        case cleanupPending
        case active(Int32?)
        case cleaning
        case cleaned
    }

    private let terminate: Terminate
    private var state: State = .bootstrapping
    private var cleanupWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    init(terminate: @escaping Terminate) {
        self.terminate = terminate
    }

    func activate(serverPID: Int32?) async {
        switch state {
        case .bootstrapping:
            state = .active(serverPID)
        case .cleanupPending:
            await clean(serverPID: serverPID)
        case .active, .cleaning, .cleaned:
            break
        }
    }

    func bootstrapFailed() {
        switch state {
        case .bootstrapping, .cleanupPending:
            state = .cleaned
            resumeCleanupWaiters()
        case .active, .cleaning, .cleaned:
            break
        }
    }

    func cleanup() async {
        switch state {
        case .bootstrapping:
            state = .cleanupPending
            await waitUntilCleaned()
        case .cleanupPending, .cleaning:
            await waitUntilCleaned()
        case .active(let serverPID):
            await clean(serverPID: serverPID)
        case .cleaned:
            break
        }
    }

    #if DEBUG
    func cleanupIsPendingForTesting() -> Bool {
        if case .cleanupPending = state { return true }
        return false
    }
    #endif

    private func clean(serverPID: Int32?) async {
        state = .cleaning
        await RemoteMoshManager.terminateBootstrappedServer(
            pid: serverPID,
            terminate: terminate
        )
        state = .cleaned
        resumeCleanupWaiters()
    }

    private func waitUntilCleaned() async {
        let waiterID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if case .cleaned = state {
                    continuation.resume()
                } else {
                    cleanupWaiters[waiterID] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelCleanupWaiter(waiterID) }
        }
    }

    private func cancelCleanupWaiter(_ waiterID: UUID) {
        cleanupWaiters.removeValue(forKey: waiterID)?.resume()
    }

    private func resumeCleanupWaiters() {
        let waiters = Array(cleanupWaiters.values)
        cleanupWaiters.removeAll(keepingCapacity: false)
        waiters.forEach { $0.resume() }
    }
}
