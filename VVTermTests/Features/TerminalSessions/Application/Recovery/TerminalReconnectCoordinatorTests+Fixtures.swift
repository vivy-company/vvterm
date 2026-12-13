import Combine
import Foundation
import Testing
@testable import VVTerm

actor ReconnectCancellationGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var started = false
    private(set) var cancellationObserved = false

    func waitIgnoringCancellation() async {
        started = true
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
        cancellationObserved = Task.isCancelled
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

actor ReconnectRetryGateSequence {
    private let gates: [ReconnectCancellationGate]
    private var nextGateIndex = 0

    init(_ gates: [ReconnectCancellationGate]) {
        self.gates = gates
    }

    func waitIgnoringCancellation() async {
        guard gates.indices.contains(nextGateIndex) else { return }
        let gate = gates[nextGateIndex]
        nextGateIndex += 1
        await gate.waitIgnoringCancellation()
    }
}

@MainActor
final class ReconnectOwnerFixture {
    var facts: [UUID: TerminalReconnectPaneFacts] = [:]
    var cleanupCount = 0
    var startCount = 0
    var failureCount = 0
    var events: [TerminalReconnectCoordinator.EventStage] = []
    var applicationIsActive = true
    var networkReadyPaneIDs: [UUID] = []
    var firstCleanupGate: ReconnectCancellationGate?
    var cleanupFailure: EternalTerminalSessionFailure?
    #if os(macOS)
    var recoveryGate: ReconnectCancellationGate?
    var recoveryCandidates: [MacTerminalRecoveryCandidate] = []
    #endif

    func access() -> TerminalReconnectAccess {
        #if os(macOS)
        TerminalReconnectAccess(
            paneFacts: { [weak self] in self?.facts[$0] },
            paneIDs: { [weak self] in self.map { Array($0.facts.keys) } ?? [] },
            paneIDsForServer: { _ in [] },
            networkPathBecameReady: { [weak self] in self?.networkReadyPaneIDs.append($0) },
            prepareTransport: { [weak self] _ in
                guard let self else { return }
                cleanupCount += 1
                if let cleanupFailure { throw cleanupFailure }
                if cleanupCount == 1, let firstCleanupGate {
                    await firstCleanupGate.waitIgnoringCancellation()
                }
            },
            startConnection: { [weak self] _ in
                guard let self else { return false }
                startCount += 1
                return true
            },
            failConnection: { [weak self] _ in self?.failureCount += 1 },
            offlineMacRecoveryPaneIDs: { [] },
            macRecoveryCandidates: { [weak self] in self?.recoveryCandidates ?? [] },
            beginEternalTerminalProbe: { _ in nil },
            hasVerifiedLiveTransport: { [weak self] _, _ in
                guard let recoveryGate = self?.recoveryGate else { return false }
                await recoveryGate.waitIgnoringCancellation()
                return false
            },
            markMoshConnected: { _ in }
        )
        #else
        TerminalReconnectAccess(
            paneFacts: { [weak self] in self?.facts[$0] },
            paneIDs: { [weak self] in self.map { Array($0.facts.keys) } ?? [] },
            paneIDsForServer: { _ in [] },
            networkPathBecameReady: { [weak self] in self?.networkReadyPaneIDs.append($0) },
            prepareTransport: { [weak self] _ in
                guard let self else { return }
                cleanupCount += 1
                if let cleanupFailure { throw cleanupFailure }
                if cleanupCount == 1, let firstCleanupGate {
                    await firstCleanupGate.waitIgnoringCancellation()
                }
            },
            startConnection: { [weak self] _ in
                guard let self else { return false }
                startCount += 1
                return true
            },
            failConnection: { [weak self] _ in self?.failureCount += 1 }
        )
        #endif
    }
}
