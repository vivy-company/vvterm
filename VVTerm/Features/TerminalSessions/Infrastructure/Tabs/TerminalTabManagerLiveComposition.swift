import Combine
import Foundation

@MainActor
enum TerminalTabManagerLiveComposition {
    private static let persistenceKey = "terminalTabsSnapshot.v1"

    static func makeManager(
        defaults: UserDefaults,
        sshClientFactory: SSHClientFactory,
        networkMonitor: NetworkMonitor,
        appLockManager: AppLockManager,
        serverManager: ServerManager,
        validateTabAccess: @escaping @MainActor (Server, TerminalSessionStateStore) throws -> Void,
        prepareInitialConnection: @escaping @MainActor (Server) -> Void,
        engagementTracker: EngagementTracker,
        liveActivityManager: LiveActivityManager,
        remoteMosh: any TerminalRemoteMoshServicing,
        remoteSessions: any TerminalRemoteSessionServicing,
        eternalTerminalResumeStore: any EternalTerminalResumeStoring,
        moshResumeStore: any MoshResumeStoring,
        terminalSurfaceStore: any TerminalSurfaceStoring,
        deviceID: String,
        themeStyle: @escaping @MainActor () -> RemoteSessionThemeStyle,
        applicationIsActive: @escaping @MainActor @Sendable () -> Bool
    ) -> TerminalTabManager {
        let remoteSessionConfiguration = TerminalRemoteSessionLiveComposition.makeConfiguration(
            defaults: defaults,
            serverManager: serverManager,
            deviceID: deviceID,
            themeStyle: themeStyle
        )
        let dependencies = TerminalTabManagerDependencies(
            sshClientFactory: sshClientFactory,
            networkReadiness: TerminalNetworkReadinessSource(
                initial: TerminalNetworkReadiness(networkMonitor.readiness),
                updates: networkMonitor.$snapshot
                    .map { TerminalNetworkReadiness($0.readiness) }
                    .removeDuplicates()
                    .eraseToAnyPublisher()
            ),
            applicationIsActive: applicationIsActive,
            appLock: TerminalAppLockSource(
                initialIsLocked: appLockManager.isAppLocked,
                updates: appLockManager.$lockState
                    .map(\.isLocked)
                    .removeDuplicates()
                    .eraseToAnyPublisher()
            ),
            effects: TerminalSessionApplicationEffects(
                authorizeServer: { server in
                    await appLockManager.ensureServerUnlocked(server)
                },
                validateTabAccess: validateTabAccess,
                prepareInitialConnection: prepareInitialConnection,
                refreshLiveActivity: { connectionStates in
                    liveActivityManager.refresh(with: connectionStates)
                },
                recordSuccessfulConnection: engagementTracker.recordSuccessfulConnection(id:),
                publishDetectedSystem: { server, identity in
                    await serverManager.publishDetectedSystemIdentity(
                        identity,
                        detectedFor: server
                    )
                },
                noteTerminalSessionEnded: { otherTerminalsActive in
                    engagementTracker.noteTerminalSessionEnded(
                        otherTerminalsActive: otherTerminalsActive
                    )
                }
            ),
            remoteMosh: remoteMosh,
            eternalTerminalRuntime: .live(
                resumeStore: eternalTerminalResumeStore,
                remoteSessions: remoteSessions,
                sshClientFactory: sshClientFactory
            )
        )
        return TerminalTabManager(
            snapshotStore: UserDefaultsTerminalTabSnapshotStore(
                defaults: defaults,
                key: persistenceKey
            ),
            dependencies: dependencies,
            remoteSessionConfiguration: remoteSessionConfiguration,
            remoteSessions: remoteSessions,
            terminalSurfaceStore: terminalSurfaceStore,
            eternalTerminalResumeStore: eternalTerminalResumeStore,
            moshRecovery: TerminalMoshRecoveryService(
                store: moshResumeStore
            )
        )
    }
}

extension RemoteMoshManager: TerminalRemoteMoshServicing {}

private extension TerminalNetworkReadiness {
    init(_ readiness: NetworkMonitor.Readiness) {
        switch readiness {
        case .unknown:
            self = .unknown
        case .ready:
            self = .ready
        case .unavailable:
            self = .unavailable
        }
    }
}
