//
//  TerminalTabManager.swift
//  VVTerm
//
//  Manages terminal tabs and their panes.
//  - Tabs are shown in the toolbar
//  - Each tab can have multiple panes via splits
//  - Panes are NOT tabs - they're split views within a tab
//

import Foundation
import Combine
import os.log

@MainActor
final class TerminalTabManager {
    // MARK: - Session State

    let sessionState: TerminalSessionStateStore
    let connectionViewSelections: ConnectionViewSelectionStore
    let presentationState = TerminalPresentationStateStore()

    // MARK: - Terminal Registry

    let terminalSurfaceStore: any TerminalSurfaceStoring
    let transportCoordinator: TerminalTransportCoordinator
    lazy var reconnectCoordinator = makeReconnectCoordinator()
    /// The current tab-open authorization attempt for each server.
    var tabOpenAttemptsByServer: [UUID: UUID] = [:]

    let titleStore = TerminalPaneTitleStore()
    let richPasteRuntimeStore = TerminalRichPasteRuntimeStore()
    #if os(iOS)
    let keyboardCoordinator = TerminalKeyboardCoordinator()
    #endif

    let remoteSessionCoordinator: TerminalRemoteSessionCoordinator

    let logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "TerminalTabManager")

    let dependencies: TerminalTabManagerDependencies
    private var stateCancellables: Set<AnyCancellable> = []

    init(
        snapshotStore: any TerminalTabSnapshotStoring,
        dependencies: TerminalTabManagerDependencies,
        remoteSessionConfiguration: TerminalRemoteSessionConfiguration,
        remoteSessions: any TerminalRemoteSessionServicing,
        terminalSurfaceStore: any TerminalSurfaceStoring,
        eternalTerminalResumeStore: any EternalTerminalResumeStoring,
        moshRecovery: any TerminalMoshRecoveryServicing
    ) {
        self.dependencies = dependencies
        let connectionViewSelections = ConnectionViewSelectionStore()
        let remoteSessionResolver = RemoteSessionAttachResolver(
            configuration: remoteSessionConfiguration,
            remoteSessions: remoteSessions
        )
        let transportLifetime = TerminalTransportLifetime()
        let runtimeEvents = PassthroughSubject<TerminalTransportSessionEvent, Never>()
        self.connectionViewSelections = connectionViewSelections
        let sessionState = TerminalSessionStateStore(
            snapshotStore: snapshotStore,
            connectionViewSelections: connectionViewSelections,
            remoteSessionResolver: remoteSessionResolver
        )
        self.sessionState = sessionState
        let remoteSessionCoordinator = TerminalRemoteSessionCoordinator(
            configuration: remoteSessionConfiguration,
            remoteSessions: remoteSessions,
            resolver: remoteSessionResolver,
            sessionState: sessionState,
            transportLifetime: transportLifetime
        )
        self.remoteSessionCoordinator = remoteSessionCoordinator
        self.terminalSurfaceStore = terminalSurfaceStore
        self.transportCoordinator = TerminalTransportCoordinator(
            lifetime: transportLifetime,
            sshClientFactory: dependencies.sshClientFactory,
            eternalTerminalResumeStore: eternalTerminalResumeStore,
            moshRecovery: moshRecovery,
            remoteMosh: dependencies.remoteMosh,
            eternalTerminalRuntimeDependencies: dependencies.eternalTerminalRuntime,
            sessionAccess: TerminalTransportSessionAccess(
                paneState: { [weak sessionState] paneId in
                    sessionState?.paneState(for: paneId)
                },
                allPaneStates: { [weak sessionState] in
                    sessionState?.allPaneStates ?? []
                },
                selectedTab: { [weak sessionState] serverId in
                    sessionState?.selectedTab(for: serverId)
                },
                tabs: { [weak sessionState] serverId in
                    sessionState?.tabs(for: serverId) ?? []
                },
                containsPane: { [weak sessionState] paneId in
                    sessionState?.containsPane(paneId) == true
                },
                workingDirectory: { [weak sessionState] paneId in
                    sessionState?.paneState(for: paneId)?.workingDirectory
                },
                shouldApplyWorkingDirectory: { [weak remoteSessionCoordinator] paneId in
                    remoteSessionCoordinator?.shouldApplyWorkingDirectory(for: paneId) == true
                },
                send: { event in
                    runtimeEvents.send(event)
                }
            ),
            remoteSessionCoordinator: remoteSessionCoordinator
        )
        runtimeEvents
            .sink { [weak self] event in
                self?.handleTransportSessionEvent(event)
            }
            .store(in: &stateCancellables)
        #if os(iOS)
        keyboardCoordinator.inputModeProvider = { [weak self] paneId in
            self?.richPasteRuntimeStore.inputMode(for: paneId) ?? .direct
        }
        keyboardCoordinator.terminalProvider = { [weak self] paneId in
            self?.terminalSurfaceStore.surface(for: paneId)?.keyboardInputSession
        }
        #endif
        sessionState.selectedTabChanges
            .dropFirst()
            .sink { [weak self] selectedTabs in
                self?.remoteSessionCoordinator.updateSelectionStatuses(selectedTabs: selectedTabs)
            }
            .store(in: &stateCancellables)
        sessionState.paneConnectionStateChanges
            .dropFirst()
            .sink { [weak self] connectionStates in
                self?.dependencies.effects.refreshLiveActivity(connectionStates)
            }
            .store(in: &stateCancellables)
        _ = reconnectCoordinator
        dependencies.effects.refreshLiveActivity(
            sessionState.connectionStates
        )
    }

    private func handleTransportSessionEvent(_ event: TerminalTransportSessionEvent) {
        switch event {
        case .activeTransport(let paneId, let state):
            setPaneTransport(state, for: paneId)
        case .eternalTerminalResumeContext(let paneId, let context):
            setRemoteSessionLifecycleContext(context, for: paneId)
        case .startupActionReplayPending(let paneId, let isPending):
            sessionState.setStartupActionReplayPending(isPending, for: paneId)
        case .connectionState(let paneId, let state):
            updatePaneState(paneId, connectionState: state)
        case .title(let paneId, let title):
            updatePaneTitle(paneId, rawTitle: title)
        case .shellEnd(let paneId, let reason, let ownership):
            handleShellEnd(for: paneId, reason: reason, ownership: ownership)
        }
    }

    private func makeReconnectCoordinator() -> TerminalReconnectCoordinator {
        let access: TerminalReconnectAccess
        #if os(macOS)
        access = TerminalReconnectAccess(
            paneFacts: { [weak self] paneId in
                self?.reconnectPaneFacts(for: paneId)
            },
            paneIDs: { [weak self] in
                self.map { Array($0.sessionState.paneIds) } ?? []
            },
            paneIDsForServer: { [weak self] serverId in
                self?.sessionState.paneStates(forServer: serverId).map(\.paneId) ?? []
            },
            networkPathBecameReady: { [weak self] paneId in
                self?.transportCoordinator.notifyEternalTerminalNetworkPathChanged(for: paneId)
            },
            prepareTransport: { [weak self] paneId in
                try await self?.transportCoordinator.prepareTransportForReconnect(paneId)
            },
            startConnection: { [weak self] paneId in
                self?.startReconnectConnection(paneId) == true
            },
            failConnection: { [weak self] paneId in
                self?.failReconnect(paneId)
            },
            offlineMacRecoveryPaneIDs: { [weak self] in
                self?.offlineMacRecoveryPaneIDs ?? []
            },
            macRecoveryCandidates: { [weak self] in
                self?.macRecoveryCandidates ?? []
            },
            beginEternalTerminalProbe: { [weak self] paneId in
                await self?.transportCoordinator.beginEternalTerminalNetworkRecoveryProbe(for: paneId)
            },
            hasVerifiedLiveTransport: { [weak self] paneId, probeID in
                await self?.transportCoordinator.hasVerifiedLiveTransport(
                    for: paneId,
                    eternalTerminalProbeID: probeID
                ) == true
            },
            markMoshConnected: { [weak self] paneId in
                self?.markMoshConnectedAfterRecoveryIfNeeded(for: paneId)
            }
        )
        #else
        access = TerminalReconnectAccess(
            paneFacts: { [weak self] paneId in
                self?.reconnectPaneFacts(for: paneId)
            },
            paneIDs: { [weak self] in
                self.map { Array($0.sessionState.paneIds) } ?? []
            },
            paneIDsForServer: { [weak self] serverId in
                self?.sessionState.paneStates(forServer: serverId).map(\.paneId) ?? []
            },
            networkPathBecameReady: { [weak self] paneId in
                self?.transportCoordinator.notifyEternalTerminalNetworkPathChanged(for: paneId)
            },
            prepareTransport: { [weak self] paneId in
                try await self?.transportCoordinator.prepareTransportForReconnect(paneId)
            },
            startConnection: { [weak self] paneId in
                self?.startReconnectConnection(paneId) == true
            },
            failConnection: { [weak self] paneId in
                self?.failReconnect(paneId)
            }
        )
        #endif
        return TerminalReconnectCoordinator(
            access: access,
            initialNetworkReadiness: dependencies.networkReadiness.initial,
            networkUpdates: dependencies.networkReadiness.updates,
            applicationIsActive: dependencies.applicationIsActive,
            initialAppIsLocked: dependencies.appLock.initialIsLocked,
            appLockUpdates: dependencies.appLock.updates,
            onEvent: { [weak self] event in
                self?.logReconnectEvent(event)
            },
            onChange: {}
        )
    }

    #if DEBUG
    convenience init(
        snapshotStore: any TerminalTabSnapshotStoring,
        networkReadinessPublisher: AnyPublisher<TerminalNetworkReadiness, Never>?,
        liveActivityRefresh: @escaping ([ConnectionState]) -> Void,
        remoteSessionConfiguration: TerminalRemoteSessionConfiguration = .testing,
        remoteSessions: any TerminalRemoteSessionServicing = UnavailableTerminalRemoteSessionService(),
        terminalSurfaceStore: any TerminalSurfaceStoring,
        eternalTerminalResumeStore: any EternalTerminalResumeStoring,
        moshRecovery: any TerminalMoshRecoveryServicing
    ) {
        self.init(
            snapshotStore: snapshotStore,
            dependencies: .testing(
                networkReadinessPublisher: networkReadinessPublisher,
                liveActivityRefresh: liveActivityRefresh
            ),
            remoteSessionConfiguration: remoteSessionConfiguration,
            remoteSessions: remoteSessions,
            terminalSurfaceStore: terminalSurfaceStore,
            eternalTerminalResumeStore: eternalTerminalResumeStore,
            moshRecovery: moshRecovery
        )
    }
    #endif

    func setPaneWorkingDirectory(_ workingDirectory: String, for paneId: UUID) {
        remoteSessionCoordinator.cancelDirectoryRefresh(for: paneId)
        sessionState.updatePane(paneId) { $0.workingDirectory = workingDirectory }
    }

    func normalizeWorkingDirectory(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let normalized: String
        if let schemeRange = trimmed.range(of: "://") {
            let afterScheme = trimmed[schemeRange.upperBound...]
            guard let pathStart = afterScheme.firstIndex(of: "/") else { return nil }
            let path = String(afterScheme[pathStart...])
            normalized = path.removingPercentEncoding ?? path
        } else {
            normalized = trimmed
        }

        guard normalized.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return normalized
    }

    func setPanePresentationOverrides(_ presentationOverrides: TerminalPresentationOverrides, for paneId: UUID) {
        sessionState.updatePane(paneId) { $0.presentationOverrides = presentationOverrides }
    }

    func setPaneTitle(_ title: String, for paneId: UUID) {
        guard titleStore.setRuntimeTitle(title, for: paneId) else { return }
        logger.info("Runtime pane title changed: \(title, privacy: .public)")
    }

    func setPaneTransport(_ state: ShellTransportState, for paneId: UUID) {
        sessionState.updatePane(paneId) { $0.transportState = state }
    }
}
