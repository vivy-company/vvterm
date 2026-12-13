import Combine
import Foundation

extension TerminalReconnectCoordinator {
    func resumeEligibleAttempts(generation: UUID? = nil) {
        let attempts = records.values.compactMap { record -> Attempt? in
            guard generation == nil || record.attempt.generation == generation else {
                return nil
            }
            switch record.attempt.phase {
            case .waitingForNetwork, .waitingForApplication, .waitingForUnlock:
                return record.attempt
            case .preparing, .connecting:
                return nil
            }
        }
        for attempt in attempts {
            waitOrBegin(attempt)
        }
    }

    func suspendConnectingAttempts(generation: UUID? = nil) {
        let activeRecords = records.values.filter { record in
            record.attempt.phase == .connecting
                && (generation == nil || record.attempt.generation == generation)
        }
        for activeRecord in activeRecords {
            let attempt = activeRecord.attempt
            guard currentRecord(for: attempt) != nil else { continue }
            records.removeValue(forKey: attempt.paneId)
            activeRecord.task?.cancel()
            emit(.invalidated, for: attempt)
            _ = requestAttempt(
                for: attempt.paneId,
                generation: attempt.generation,
                requiresReadyNetwork: activeRecord.requiresReadyNetwork,
                replacingCurrent: true
            )
        }
    }

    func suspendConnectingAttemptsRequiringReadyNetwork() {
        let activeRecords = records.values.filter {
            $0.attempt.phase == .connecting && $0.requiresReadyNetwork
        }
        for activeRecord in activeRecords {
            let attempt = activeRecord.attempt
            guard currentRecord(for: attempt) != nil else { continue }
            records.removeValue(forKey: attempt.paneId)
            activeRecord.task?.cancel()
            emit(.invalidated, for: attempt)
            _ = requestAttempt(
                for: attempt.paneId,
                generation: attempt.generation,
                requiresReadyNetwork: true,
                replacingCurrent: true
            )
        }
    }

    func markNetworkUnavailable(for generation: UUID) {
        let matching = records.values.filter { $0.attempt.generation == generation }
        for record in matching where record.attempt.phase != .connecting {
            records[record.attempt.paneId]?.requiresReadyNetwork = true
        }
        suspendConnectingAttempts(generation: generation)
    }

    func markNetworkReady(for generation: UUID) {
        resumeEligibleAttempts(generation: generation)
    }

    @discardableResult
    func requestWaitingForNetwork(
        for paneId: UUID,
        generation: UUID,
        replacingCurrent: Bool
    ) -> Bool {
        guard access.paneFacts(paneId) != nil else { return false }
        return requestAttempt(
            for: paneId,
            generation: generation,
            requiresReadyNetwork: true,
            replacingCurrent: replacingCurrent
        )
    }

    func reconcileAutomaticReconnect(for paneId: UUID) {
        guard let context = automaticContexts[paneId],
              let facts = access.paneFacts(paneId) else {
            cancelAutomaticRetry(for: paneId)
            return
        }

        if TerminalAutoReconnectPolicy.shouldAttempt(
            sceneIsActive: context.sceneIsActive,
            applicationIsActive: applicationIsActive,
            appIsLocked: appIsLocked,
            networkReadiness: currentNetworkReadiness,
            automaticReconnectAllowed: context.automaticReconnectAllowed,
            reconnectInFlight: records[paneId] != nil,
            hasEstablishedConnection: facts.hasEstablishedConnection,
            connectionState: facts.connectionState
        ) {
            cancelAutomaticRetry(for: paneId)
            _ = request(for: paneId, requiresReadyNetwork: true)
            return
        }

        if TerminalAutoReconnectPolicy.shouldScheduleRetry(
            automaticReconnectAllowed: context.automaticReconnectAllowed,
            hasEstablishedConnection: facts.hasEstablishedConnection,
            connectionState: facts.connectionState
        ) {
            scheduleAutomaticRetry(for: paneId)
        } else {
            cancelAutomaticRetry(for: paneId)
        }
    }

    func reconcileFailedAutomaticRetry(for paneId: UUID) {
        guard let context = automaticContexts[paneId],
              let facts = access.paneFacts(paneId),
              TerminalAutoReconnectPolicy.shouldScheduleRetry(
                automaticReconnectAllowed: context.automaticReconnectAllowed,
                hasEstablishedConnection: facts.hasEstablishedConnection,
                connectionState: facts.connectionState
              ) else {
            cancelAutomaticRetry(for: paneId)
            return
        }
        scheduleAutomaticRetry(for: paneId)
    }

    func reconcileAllAutomaticReconnects() {
        for paneId in Array(automaticContexts.keys) {
            reconcileAutomaticReconnect(for: paneId)
        }
    }

    private func scheduleAutomaticRetry(for paneId: UUID) {
        guard automaticRetries[paneId] == nil else { return }
        let retry = AutomaticRetry()
        let sleep = sleep
        let retryDelay = retryDelay
        retry.task = Task { [weak self] in
            do {
                try await sleep(retryDelay)
            } catch {
                return
            }
            self?.automaticRetryDeadlineReached(for: paneId, retry: retry)
        }
        automaticRetries[paneId] = retry
    }

    private func automaticRetryDeadlineReached(for paneId: UUID, retry: AutomaticRetry) {
        guard automaticRetries[paneId] === retry else { return }
        automaticRetries.removeValue(forKey: paneId)
        reconcileAutomaticReconnect(for: paneId)
    }

    func currentRecord(for attempt: Attempt) -> Record? {
        guard let record = records[attempt.paneId], record.attempt.id == attempt.id else {
            return nil
        }
        return record
    }

    func removeAttempt(for paneId: UUID, event: EventStage) {
        guard let record = records.removeValue(forKey: paneId) else { return }
        record.task?.cancel()
        emit(event, for: record.attempt)
        notifyChange()
    }

    func invalidateAllAttempts() {
        let activeRecords = Array(records.values)
        records.removeAll()
        for record in activeRecords {
            record.task?.cancel()
            emit(.invalidated, for: record.attempt)
        }
        if !activeRecords.isEmpty {
            notifyChange()
        }
    }

    func resetPlatformRecovery() {
        #if os(macOS)
        macRecoveryTask?.cancel()
        macRecoveryTask = nil
        macReconciliationID = nil
        macRecoveryGate = MacTerminalRecoveryGate()
        #elseif os(iOS)
        iosNetworkRecoveryGate = TerminalNetworkRecoveryGate()
        #endif
    }

    func emit(_ stage: EventStage, for attempt: Attempt) {
        onEvent(Event(
            attempt: attempt,
            stage: stage,
            systemUptime: Foundation.ProcessInfo.processInfo.systemUptime
        ))
    }

    func notifyChange() {
        objectWillChange.send()
        onChange()
    }
}
