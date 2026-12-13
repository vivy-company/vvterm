import Combine
import Foundation

extension TerminalReconnectCoordinator {
    func connectionStateDidChange(for paneId: UUID) {
        guard let facts = access.paneFacts(paneId) else {
            removePane(paneId)
            return
        }

        #if os(iOS)
        if facts.connectionState.isConnecting,
           facts.hasEstablishedConnection,
           currentNetworkReadiness == .unavailable {
            _ = queueIOSReconnectUntilNetworkReady(for: paneId)
        }
        #endif

        switch facts.connectionState {
        case .connecting, .reconnecting:
            cancelAutomaticRetry(for: paneId)
        case .failed:
            complete(for: paneId)
            reconcileFailedAutomaticRetry(for: paneId)
            return
        case .disconnected, .connected, .idle:
            complete(for: paneId)
        }
        reconcileAutomaticReconnect(for: paneId)
    }

    func invalidatePreparations(forServer serverId: UUID) {
        for paneId in access.paneIDsForServer(serverId) {
            invalidate(for: paneId)
        }
    }

    func complete(for paneId: UUID) {
        removeAttempt(for: paneId, event: .completed)
    }

    func invalidate(for paneId: UUID) {
        removeAttempt(for: paneId, event: .invalidated)
    }

    func removePane(_ paneId: UUID) {
        invalidate(for: paneId)
        cancelAutomaticRetry(for: paneId)
        automaticContexts.removeValue(forKey: paneId)
        connectionGenerations.removeValue(forKey: paneId)
    }

    func prepareForApplicationTermination() {
        invalidateAllAttempts()
        automaticRetries.values.forEach { $0.cancel() }
        automaticRetries.removeAll()
        automaticContexts.removeAll()
        resetPlatformRecovery()
    }

    func reset() {
        prepareForApplicationTermination()
        connectionGenerations.removeAll()
    }

    @discardableResult
    func requestAttempt(
        for paneId: UUID,
        generation: UUID,
        requiresReadyNetwork: Bool,
        replacingCurrent: Bool
    ) -> Bool {
        if let current = records[paneId] {
            if current.attempt.generation == generation || !replacingCurrent {
                return false
            }
            current.task?.cancel()
            emit(.invalidated, for: current.attempt)
        }

        let attempt = Attempt(
            id: UUID(),
            paneId: paneId,
            generation: generation,
            startedAt: now(),
            phase: .preparing
        )
        records[paneId] = Record(
            attempt: attempt,
            requiresReadyNetwork: requiresReadyNetwork,
            task: nil
        )
        emit(.preparationStarted, for: attempt)
        notifyChange()
        emit(.cleanupStarted, for: attempt)

        let prepareTransport = access.prepareTransport
        let timeout = preparationTimeout
        let sleep = sleep
        records[paneId]?.task = Task { [weak self] in
            let outcome = await Self.performCleanup(
                paneId: attempt.paneId,
                timeout: timeout,
                sleep: sleep,
                prepareTransport: prepareTransport
            )
            self?.preparationFinished(attempt, outcome: outcome)
        }
        return true
    }

    private nonisolated static func performCleanup(
        paneId: UUID,
        timeout: Duration,
        sleep: @escaping Sleep,
        prepareTransport: @escaping @MainActor @Sendable (UUID) async throws -> Void
    ) async -> CleanupOutcome {
        do {
            try await HardOperationDeadline.run(
                timeout: timeout,
                sleep: sleep,
                operation: {
                    try await prepareTransport(paneId)
                }
            )
            return .completed
        } catch is CancellationError {
            return .cancelled
        } catch HardOperationDeadlineError.exceeded {
            return .deadline
        } catch {
            return .failed
        }
    }

    private func preparationFinished(_ attempt: Attempt, outcome: CleanupOutcome) {
        guard outcome != .cancelled else { return }
        guard currentRecord(for: attempt) != nil else {
            emit(.staleResultRejected, for: attempt)
            return
        }
        if outcome == .failed {
            removeAttempt(for: attempt.paneId, event: .cleanupFailed)
            return
        }
        emit(outcome == .completed ? .cleanupCompleted : .preparationDeadline, for: attempt)
        waitOrBegin(attempt)
    }

    func waitOrBegin(_ attempt: Attempt) {
        guard let record = currentRecord(for: attempt) else { return }
        switch waitPhase(for: record) {
        case .none:
            beginConnection(attempt)
        case .some(let phase):
            wait(attempt, phase: phase)
        }
    }

    private func beginConnection(_ attempt: Attempt) {
        guard var record = currentRecord(for: attempt),
              waitPhase(for: record) == nil else { return }
        record.attempt.phase = .connecting
        record.task = nil
        records[attempt.paneId] = record

        let previousGeneration = connectionGenerations[attempt.paneId]
        connectionGenerations[attempt.paneId] = UUID()
        guard access.startConnection(attempt.paneId) else {
            records.removeValue(forKey: attempt.paneId)
            connectionGenerations[attempt.paneId] = previousGeneration
            emit(.staleResultRejected, for: attempt)
            notifyChange()
            return
        }

        emit(.connecting, for: record.attempt)
        notifyChange()
        let sleep = sleep
        let connectionTimeout = connectionTimeout
        let preparationTimeout = preparationTimeout
        let prepareTransport = access.prepareTransport
        records[attempt.paneId]?.task = Task { [weak self] in
            do {
                try await sleep(connectionTimeout)
            } catch {
                return
            }
            guard self?.beginConnectionDeadline(record.attempt) == true else { return }
            let outcome = await Self.performCleanup(
                paneId: record.attempt.paneId,
                timeout: preparationTimeout,
                sleep: sleep,
                prepareTransport: prepareTransport
            )
            self?.connectionDeadlineFinished(record.attempt, outcome: outcome)
        }
    }

    private func beginConnectionDeadline(_ attempt: Attempt) -> Bool {
        guard currentRecord(for: attempt) != nil else {
            emit(.staleResultRejected, for: attempt)
            return false
        }
        emit(.connectionDeadline, for: attempt)
        emit(.cleanupStarted, for: attempt)
        return true
    }

    private func connectionDeadlineFinished(_ attempt: Attempt, outcome: CleanupOutcome) {
        guard outcome != .cancelled else { return }
        guard currentRecord(for: attempt) != nil else {
            emit(.staleResultRejected, for: attempt)
            return
        }
        if outcome == .failed {
            removeAttempt(for: attempt.paneId, event: .cleanupFailed)
            return
        }
        emit(outcome == .completed ? .cleanupCompleted : .cleanupDeadline, for: attempt)
        records.removeValue(forKey: attempt.paneId)
        access.failConnection(attempt.paneId)
        notifyChange()
    }

    private func wait(_ attempt: Attempt, phase: Phase) {
        guard var record = currentRecord(for: attempt) else { return }
        record.attempt.phase = phase
        record.task = nil
        records[attempt.paneId] = record
        emit(eventStage(for: phase), for: record.attempt)
        notifyChange()
    }

    private func waitPhase(for record: Record) -> Phase? {
        if record.requiresReadyNetwork, currentNetworkReadiness != .ready {
            return .waitingForNetwork
        }
        if !applicationIsActive {
            return .waitingForApplication
        }
        if appIsLocked {
            return .waitingForUnlock
        }
        return nil
    }

    private func eventStage(for phase: Phase) -> EventStage {
        switch phase {
        case .waitingForNetwork: .waitingForNetwork
        case .waitingForApplication: .waitingForApplication
        case .waitingForUnlock: .waitingForUnlock
        case .preparing, .connecting:
            preconditionFailure("A wait event requires a wait phase")
        }
    }
}
