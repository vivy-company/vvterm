import Combine
import Foundation
import os.log

extension ServerStatsCollector {
    func performTrackedOperation<Output>(
        for attempt: CollectionAttempt,
        operation: @MainActor @escaping (any ServerStatsCollectionSession) async throws -> Output
    ) async throws -> Output {
        guard isCurrentCollectionAttempt(attempt.attemptIdentity) else {
            throw ProcessControlError.notConnected
        }

        let result = TrackedOperationResult<Output>()
        let operationID = ObjectIdentifier(result)
        let task = Task { @MainActor in
            do {
                result.value = .success(try await operation(attempt.session))
            } catch {
                result.value = .failure(error)
            }
        }
        attempt.operationTasks[operationID] = task
        defer { attempt.operationTasks.removeValue(forKey: operationID) }

        await task.value
        guard isCurrentCollectionAttempt(attempt.attemptIdentity) else {
            throw ProcessControlError.notConnected
        }
        guard let value = result.value else {
            throw CancellationError()
        }
        return try value.get()
    }

    func supersedeActiveAttempt() {
        guard let attempt = activeAttempt else { return }
        activeAttempt = nil
        cancel(attempt)
    }

    func cancel(_ attempt: CollectionAttempt) {
        attempt.cancelAllTasks()
        guard attempt.identity.ownership == .owned else { return }

        let cleanupID = ObjectIdentifier(attempt.attemptIdentity)
        let session = attempt.session
        let task = Task { @MainActor [weak self, session] in
            await session.disconnect()
            self?.cleanupTasks.removeValue(forKey: cleanupID)
        }
        cleanupTasks[cleanupID] = task
    }

    func currentCollectionAttempt(
        _ attemptIdentity: AttemptIdentity
    ) -> CollectionAttempt? {
        guard activeAttempt?.attemptIdentity === attemptIdentity else { return nil }
        return activeAttempt
    }

    func isCurrentCollectionAttempt(_ attemptIdentity: AttemptIdentity) -> Bool {
        activeAttempt?.attemptIdentity === attemptIdentity
    }

    // MARK: - Stats Collection

    func collectStats(attemptIdentity: AttemptIdentity) async {
        guard let attempt = currentCollectionAttempt(attemptIdentity) else { return }

        do {
            if let preparation = await attempt.session.prepareIfNeeded() {
                guard currentCollectionAttempt(attemptIdentity) != nil else { return }
                logger.info("Detected remote platform: \(preparation.platformName)")
                applyProfile(preparation.profile)
            }

            let collectedStats = try await attempt.session.collectStats(
                collectDocker: attempt.collectDocker
            )
            guard currentCollectionAttempt(attemptIdentity) != nil else { return }
            applyCollectedSnapshot(collectedStats)
        } catch is CancellationError {
            return
        } catch {
            guard currentCollectionAttempt(attemptIdentity) != nil else { return }
            logger.error("Failed to collect stats: \(error.localizedDescription)")
            finishCollection(
                attemptID: attempt.id,
                attemptIdentity: attemptIdentity,
                failure: .external(detail: error.localizedDescription)
            )
        }
    }

    func resetCollectionState() {
        cpuHistory = []
        memoryHistory = []
        networkRxHistory = []
        networkTxHistory = []
        gpuUtilizationHistoryByDeviceID = [:]
        dockerCPUHistory = []
        dockerMemoryHistory = []
    }

    private func applyProfile(_ profile: HardwareProfile?) {
        let hardwareProfile = profile ?? .empty
        stats.hardware = hardwareProfile
        stats.hostname = hardwareProfile.hostname
        stats.osInfo = hardwareProfile.osInfo
        let profileCPUCount = hardwareProfile.cpuThreads > 0
            ? hardwareProfile.cpuThreads
            : hardwareProfile.cpuCores
        if profileCPUCount > 0 {
            stats.cpuCores = profileCPUCount
        }
        if stats.memoryTotal == 0 {
            stats.memoryTotal = hardwareProfile.memoryTotal
        }
    }

    func applyCollectedSnapshot(_ collectedStats: ServerStats) {
        var newStats = collectedStats
        let existingStats = stats
        let collectedCPUCoreCount = newStats.cpuCores
        newStats.hostname = existingStats.hostname
        newStats.osInfo = existingStats.osInfo
        newStats.cpuCores = Self.resolvedCPUCoreCount(
            existing: existingStats.cpuCores,
            collected: collectedCPUCoreCount
        )
        newStats.hardware = existingStats.hardware
        if newStats.gpuSamples.isEmpty, !existingStats.gpuSamples.isEmpty {
            newStats.gpuSamples = existingStats.gpuSamples
        }
        applyCollectedStats(newStats)
    }

    private func applyCollectedStats(_ newStats: ServerStats) {
        stats = newStats
        // Counter-based collectors report zero until a second sample establishes CPU usage.
        if let attempt = activeAttempt, !cpuHistory.isEmpty || newStats.cpuUsage > 0 {
            onSample(newStats, attempt.serverID)
        }

        cpuHistory.append(StatsPoint(timestamp: newStats.timestamp, value: newStats.cpuUsage))
        memoryHistory.append(StatsPoint(timestamp: newStats.timestamp, value: newStats.memoryPercent))
        networkRxHistory.append(StatsPoint(timestamp: newStats.timestamp, value: Double(newStats.networkRxSpeed)))
        networkTxHistory.append(StatsPoint(timestamp: newStats.timestamp, value: Double(newStats.networkTxSpeed)))
        dockerCPUHistory.append(StatsPoint(timestamp: newStats.timestamp, value: newStats.docker.aggregateCPUPercent))
        dockerMemoryHistory.append(StatsPoint(timestamp: newStats.timestamp, value: newStats.docker.memoryPercent))
        appendGPUHistory(from: newStats)

        if cpuHistory.count > 60 { cpuHistory.removeFirst() }
        if memoryHistory.count > 60 { memoryHistory.removeFirst() }
        if networkRxHistory.count > 60 { networkRxHistory.removeFirst() }
        if networkTxHistory.count > 60 { networkTxHistory.removeFirst() }
        if dockerCPUHistory.count > 60 { dockerCPUHistory.removeFirst() }
        if dockerMemoryHistory.count > 60 { dockerMemoryHistory.removeFirst() }
    }

    private func appendGPUHistory(from newStats: ServerStats) {
        for sample in newStats.gpuSamples {
            guard let utilization = sample.utilizationPercent else { continue }
            var history = gpuUtilizationHistoryByDeviceID[sample.deviceID] ?? []
            history.append(StatsPoint(timestamp: newStats.timestamp, value: utilization))
            if history.count > 60 {
                history.removeFirst(history.count - 60)
            }
            gpuUtilizationHistoryByDeviceID[sample.deviceID] = history
        }
    }

    nonisolated static func resolvedCPUCoreCount(existing: Int, collected: Int) -> Int {
        if existing > 0, collected > 0 {
            return max(existing, collected)
        }
        if existing > 0 {
            return existing
        }
        return max(collected, 0)
    }
}

nonisolated enum ProcessControlError: Error, Equatable, Sendable {
    case notConnected
    case protectedProcess
}
