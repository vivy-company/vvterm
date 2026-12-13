import Combine
import Foundation

nonisolated struct TerminalReconnectPaneFacts: Sendable {
    let connectionState: ConnectionState
    let hasEstablishedConnection: Bool
}

#if os(macOS)
nonisolated struct MacTerminalRecoveryCandidate: Sendable {
    let paneId: UUID
    let strategy: MacTerminalRecoveryPolicy.ReadyStrategy
}
#endif

@MainActor
struct TerminalReconnectAccess {
    let paneFacts: @MainActor @Sendable (UUID) -> TerminalReconnectPaneFacts?
    let paneIDs: @MainActor @Sendable () -> [UUID]
    let paneIDsForServer: @MainActor @Sendable (UUID) -> [UUID]
    let networkPathBecameReady: @MainActor @Sendable (UUID) -> Void
    let prepareTransport: @MainActor @Sendable (UUID) async throws -> Void
    let startConnection: @MainActor @Sendable (UUID) -> Bool
    let failConnection: @MainActor @Sendable (UUID) -> Void

    #if os(macOS)
    let offlineMacRecoveryPaneIDs: @MainActor @Sendable () -> [UUID]
    let macRecoveryCandidates: @MainActor @Sendable () -> [MacTerminalRecoveryCandidate]
    let beginEternalTerminalProbe: @MainActor @Sendable (UUID) async -> UUID?
    let hasVerifiedLiveTransport: @MainActor @Sendable (UUID, UUID?) async -> Bool
    let markMoshConnected: @MainActor @Sendable (UUID) -> Void
    #endif
}

@MainActor
final class TerminalReconnectCoordinator: ObservableObject {
    nonisolated enum Phase: Hashable, Sendable {
        case preparing
        case waitingForNetwork
        case waitingForApplication
        case waitingForUnlock
        case connecting
    }

    nonisolated struct Attempt: Hashable, Sendable {
        let id: UUID
        let paneId: UUID
        let generation: UUID
        let startedAt: Date
        var phase: Phase
    }

    nonisolated enum EventStage: String, Equatable, Sendable {
        case preparationStarted
        case cleanupStarted
        case cleanupCompleted
        case cleanupFailed
        case preparationDeadline
        case waitingForNetwork
        case waitingForApplication
        case waitingForUnlock
        case connecting
        case connectionDeadline
        case cleanupDeadline
        case completed
        case invalidated
        case staleResultRejected
    }

    nonisolated struct Event: Sendable {
        let attempt: Attempt
        let stage: EventStage
        let systemUptime: TimeInterval
    }

    nonisolated enum CleanupOutcome: Equatable, Sendable {
        case completed
        case deadline
        case cancelled
        case failed
    }

    typealias Sleep = @Sendable (Duration) async throws -> Void
    typealias EventHandler = @MainActor @Sendable (Event) -> Void

    struct Record {
        var attempt: Attempt
        var requiresReadyNetwork: Bool
        var task: Task<Void, Never>?
    }

    struct AutomaticContext {
        var sceneIsActive: Bool
        var automaticReconnectAllowed: Bool
    }

    final class AutomaticRetry {
        var task: Task<Void, Never>?

        func cancel() {
            task?.cancel()
        }
    }

    let access: TerminalReconnectAccess
    let preparationTimeout: Duration
    let connectionTimeout: Duration
    let retryDelay: Duration
    private let applicationIsActiveQuery: @MainActor @Sendable () -> Bool
    let now: @Sendable () -> Date
    let sleep: Sleep
    let onEvent: EventHandler
    let onChange: @MainActor @Sendable () -> Void

    var records: [UUID: Record] = [:]
    var connectionGenerations: [UUID: UUID] = [:]
    var automaticContexts: [UUID: AutomaticContext] = [:]
    var automaticRetries: [UUID: AutomaticRetry] = [:]
    private var signalCancellables: Set<AnyCancellable> = []

    private(set) var currentNetworkReadiness: TerminalNetworkReadiness
    private(set) var applicationIsActive: Bool
    private(set) var appIsLocked: Bool

    var applicationActivityIsActive: Bool {
        applicationIsActiveQuery()
    }

    #if os(macOS)
    var macRecoveryGate = MacTerminalRecoveryGate()
    var macReconciliationID: UUID?
    var macRecoveryTask: Task<Void, Never>?
    #elseif os(iOS)
    var iosNetworkRecoveryGate = TerminalNetworkRecoveryGate()
    #endif

    init(
        access: TerminalReconnectAccess,
        initialNetworkReadiness: TerminalNetworkReadiness,
        networkUpdates: AnyPublisher<TerminalNetworkReadiness, Never>? = nil,
        applicationIsActive: @escaping @MainActor @Sendable () -> Bool,
        initialAppIsLocked: Bool,
        appLockUpdates: AnyPublisher<Bool, Never>? = nil,
        preparationTimeout: Duration = .seconds(5),
        connectionTimeout: Duration = .seconds(45),
        retryDelay: Duration = .seconds(5),
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping Sleep = { duration in try await Task.sleep(for: duration) },
        onEvent: @escaping EventHandler = { _ in },
        onChange: @escaping @MainActor @Sendable () -> Void
    ) {
        self.access = access
        self.currentNetworkReadiness = initialNetworkReadiness
        self.applicationIsActiveQuery = applicationIsActive
        self.applicationIsActive = applicationIsActive()
        self.appIsLocked = initialAppIsLocked
        self.preparationTimeout = preparationTimeout
        self.connectionTimeout = connectionTimeout
        self.retryDelay = retryDelay
        self.now = now
        self.sleep = sleep
        self.onEvent = onEvent
        self.onChange = onChange

        networkUpdates?
            .sink { [weak self] readiness in
                self?.receiveNetworkReadiness(readiness)
            }
            .store(in: &signalCancellables)
        appLockUpdates?
            .sink { [weak self] isLocked in
                self?.receiveAppLock(isLocked)
            }
            .store(in: &signalCancellables)
    }

    isolated deinit {
        records.values.forEach { $0.task?.cancel() }
        automaticRetries.values.forEach { $0.cancel() }
        #if os(macOS)
        macRecoveryTask?.cancel()
        #endif
        signalCancellables.forEach { $0.cancel() }
    }

    func attempt(for paneId: UUID) -> Attempt? {
        records[paneId]?.attempt
    }

    var activePaneIDs: Set<UUID> {
        Set(records.keys)
    }

    func connectionGeneration(for paneId: UUID) -> UUID {
        connectionGenerations[paneId] ?? paneId
    }

    var recoveryPaneIDs: [UUID] {
        access.paneIDs()
    }

    func recoveryPaneFacts(for paneId: UUID) -> TerminalReconnectPaneFacts? {
        access.paneFacts(paneId)
    }

    #if os(macOS)
    var offlineMacRecoveryPaneIDs: [UUID] {
        access.offlineMacRecoveryPaneIDs()
    }

    var macRecoveryCandidates: [MacTerminalRecoveryCandidate] {
        access.macRecoveryCandidates()
    }

    func beginEternalTerminalRecoveryProbe(_ paneId: UUID) async -> UUID? {
        await access.beginEternalTerminalProbe(paneId)
    }

    func verifyLiveTransport(
        for paneId: UUID,
        eternalTerminalProbeID: UUID?
    ) async -> Bool {
        await access.hasVerifiedLiveTransport(paneId, eternalTerminalProbeID)
    }

    func markMoshConnectedIfNeeded(_ paneId: UUID) {
        access.markMoshConnected(paneId)
    }
    #endif

    @discardableResult
    func request(
        for paneId: UUID,
        requiresReadyNetwork: Bool,
        generation: UUID = UUID(),
        replacingCurrent: Bool = false
    ) -> Bool {
        guard access.paneFacts(paneId) != nil else { return false }

        #if os(iOS)
        if currentNetworkReadiness == .unavailable {
            return queueIOSReconnectUntilNetworkReady(
                for: paneId,
                replacingCurrent: replacingCurrent
            )
        }
        #endif

        guard !requiresReadyNetwork || currentNetworkReadiness == .ready else {
            return false
        }
        return requestAttempt(
            for: paneId,
            generation: generation,
            requiresReadyNetwork: requiresReadyNetwork,
            replacingCurrent: replacingCurrent
        )
    }

    func receiveApplicationActivity(_ isActive: Bool) {
        guard applicationIsActive != isActive else {
            if isActive {
                resumeEligibleAttempts()
                reconcileAllAutomaticReconnects()
                #if os(macOS)
                startMacReconciliationIfEligible()
                #endif
            }
            return
        }
        applicationIsActive = isActive
        if isActive {
            resumeEligibleAttempts()
            reconcileAllAutomaticReconnects()
            #if os(macOS)
            startMacReconciliationIfEligible()
            #endif
        } else {
            suspendConnectingAttempts()
            #if os(macOS)
            pauseMacReconciliation()
            #endif
        }
    }

    func receiveAppLock(_ isLocked: Bool) {
        guard appIsLocked != isLocked else { return }
        appIsLocked = isLocked
        if isLocked {
            suspendConnectingAttempts()
            #if os(macOS)
            pauseMacReconciliation()
            #endif
        } else {
            resumeEligibleAttempts()
            reconcileAllAutomaticReconnects()
            #if os(macOS)
            startMacReconciliationIfEligible()
            #endif
        }
    }

    func receiveNetworkReadiness(_ readiness: TerminalNetworkReadiness) {
        guard currentNetworkReadiness != readiness else { return }
        currentNetworkReadiness = readiness
        if readiness == .ready {
            for paneId in access.paneIDs() {
                access.networkPathBecameReady(paneId)
            }
        }
        #if os(macOS)
        receiveMacRecoverySignal(.networkChanged(readiness))
        #elseif os(iOS)
        handleIOSNetworkReadinessChange(readiness)
        #endif
        if readiness == .ready {
            resumeEligibleAttempts()
        } else {
            suspendConnectingAttemptsRequiringReadyNetwork()
        }
        reconcileAllAutomaticReconnects()
    }

    func reconcileAutomaticReconnect(
        for paneId: UUID,
        sceneIsActive: Bool,
        automaticReconnectAllowed: Bool
    ) {
        automaticContexts[paneId] = AutomaticContext(
            sceneIsActive: sceneIsActive,
            automaticReconnectAllowed: automaticReconnectAllowed
        )
        receiveApplicationActivity(applicationActivityIsActive)
        reconcileAutomaticReconnect(for: paneId)
    }

    func removeAutomaticReconnectContext(for paneId: UUID) {
        automaticContexts.removeValue(forKey: paneId)
        cancelAutomaticRetry(for: paneId)
    }

    func cancelAutomaticRetry(for paneId: UUID) {
        automaticRetries.removeValue(forKey: paneId)?.cancel()
    }
}
