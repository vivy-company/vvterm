import CloudKit
import Foundation
import Testing
@testable import VVTerm

actor CloudKitAccountStatusGate {
    private var continuations: [CheckedContinuation<CKAccountStatus, Never>] = []

    func next() async -> CKAccountStatus {
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func waitForPendingRequest() async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while clock.now < deadline {
            if !continuations.isEmpty { return true }
            await Task.yield()
        }
        return !continuations.isEmpty
    }

    func resumeNext(with status: CKAccountStatus) {
        guard !continuations.isEmpty else { return }
        continuations.removeFirst().resume(returning: status)
    }
}

actor CloudKitOperationGate {
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilBlocked() async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while clock.now < deadline {
            if continuation != nil { return true }
            await Task.yield()
        }
        return continuation != nil
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
final class CloudKitSyncEnabledState {
    var value = true
}
