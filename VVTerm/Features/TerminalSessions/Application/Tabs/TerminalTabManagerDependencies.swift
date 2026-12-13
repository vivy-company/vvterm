import Combine
import Foundation

nonisolated enum TerminalNetworkReadiness: String, Hashable, Sendable {
    case unknown
    case ready
    case unavailable
}

nonisolated enum TerminalRemoteSessionDefaults {
    static let enabledKey = "terminalRemoteSessionEnabledDefault"
    static let backendIdentifierKey = "terminalRemoteSessionBackendIdentifierDefault"
    static let startupBehaviorKey = "terminalRemoteSessionStartupBehaviorDefault"
    static let legacyEnabledKey = "terminalTmuxEnabledDefault"
    static let legacyStartupBehaviorKey = "terminalTmuxStartupBehaviorDefault"
}

nonisolated protocol TerminalRemoteSessionServicing: Sendable {
    var backendMetadata: [RemoteSessionBackendMetadata] { get }
    func managedIdentifier(
        deviceID: String,
        entityID: UUID,
        serverName: String,
        backendIdentifier: RemoteSessionBackendIdentifier
    ) throws -> RemoteSessionIdentifier
    func availability(
        for backendIdentifier: RemoteSessionBackendIdentifier,
        using client: SSHClient
    ) async -> RemoteSessionAvailability
    func listSessions(
        scope: RemoteSessionListScope,
        using client: SSHClient,
        runtime: RemoteSessionRuntime
    ) async throws -> [RemoteSessionDescriptor]
    func launchPlan(
        for request: RemoteSessionLaunchRequest,
        runtime: RemoteSessionRuntime
    ) async throws -> RemoteSessionBackendLaunchPlan
    func killSession(
        _ identifier: RemoteSessionIdentifier,
        using client: SSHClient,
        runtime: RemoteSessionRuntime?
    ) async
    func cleanupSessions(
        keeping identifiers: @escaping @Sendable () async throws -> Set<RemoteSessionIdentifier>,
        using client: SSHClient,
        runtime: RemoteSessionRuntime
    ) async throws
    func currentWorkingDirectory(
        for attachment: RemoteSessionAttachment,
        using client: SSHClient,
        runtime: RemoteSessionRuntime?
    ) async -> String?
}

extension TerminalRemoteSessionServicing {
    nonisolated func managedIdentifier(
        deviceID: String,
        entityID: UUID,
        serverName: String,
        backendIdentifier: RemoteSessionBackendIdentifier
    ) throws -> RemoteSessionIdentifier {
        try RemoteSessionManagedIdentifierPolicy.identifier(
            backendIdentifier: backendIdentifier,
            serverName: serverName,
            deviceID: deviceID,
            entityID: entityID
        )
    }

}

nonisolated protocol TerminalRemoteMoshServicing: Sendable {
    func installMoshServer(using client: SSHClient) async throws
}

@MainActor
struct TerminalNetworkReadinessSource {
    let initial: TerminalNetworkReadiness
    let updates: AnyPublisher<TerminalNetworkReadiness, Never>
}

@MainActor
struct TerminalAppLockSource {
    let initialIsLocked: Bool
    let updates: AnyPublisher<Bool, Never>
}

@MainActor
struct TerminalSessionApplicationEffects {
    let authorizeServer: (Server) async -> Bool
    let validateTabAccess: (Server, TerminalSessionStateStore) throws -> Void
    let prepareInitialConnection: (Server) -> Void
    let refreshLiveActivity: ([ConnectionState]) -> Void
    let recordSuccessfulConnection: (UUID) -> Void
    let publishDetectedSystem: (Server, RemoteSystemIdentity) async -> Void
    let noteTerminalSessionEnded: (Bool) -> Void
}

@MainActor
struct TerminalRemoteSessionConfiguration {
    struct ServerSettings {
        let name: String
        let enabledOverride: Bool?
        let backendIdentifier: RemoteSessionBackendIdentifier
        let startupBehaviorOverride: RemoteSessionStartupBehavior?
        let startupAction: RemoteShellStartupAction?
    }

    let deviceID: String
    let enabledByDefault: () -> Bool
    let backendIdentifierByDefault: () -> RemoteSessionBackendIdentifier
    let startupBehaviorByDefault: () -> RemoteSessionStartupBehavior
    let serverSettings: (UUID) -> ServerSettings?
    let themeStyle: @MainActor () -> RemoteSessionThemeStyle
}

@MainActor
struct TerminalTabManagerDependencies {
    let sshClientFactory: SSHClientFactory
    let networkReadiness: TerminalNetworkReadinessSource
    let applicationIsActive: @MainActor @Sendable () -> Bool
    let appLock: TerminalAppLockSource
    let effects: TerminalSessionApplicationEffects
    let remoteMosh: any TerminalRemoteMoshServicing
    let eternalTerminalRuntime: EternalTerminalRuntimeDependencies
}

#if DEBUG
extension TerminalTabManagerDependencies {
    static func testing(
        networkReadinessPublisher: AnyPublisher<TerminalNetworkReadiness, Never>?,
        liveActivityRefresh: @escaping ([ConnectionState]) -> Void
    ) -> Self {
        let updates = networkReadinessPublisher
            ?? Empty<TerminalNetworkReadiness, Never>().eraseToAnyPublisher()
        return Self(
            sshClientFactory: .testing(),
            networkReadiness: TerminalNetworkReadinessSource(
                initial: .ready,
                updates: updates
            ),
            applicationIsActive: { true },
            appLock: TerminalAppLockSource(
                initialIsLocked: false,
                updates: Empty<Bool, Never>().eraseToAnyPublisher()
            ),
            effects: TerminalSessionApplicationEffects(
                authorizeServer: { _ in true },
                validateTabAccess: { _, _ in },
                prepareInitialConnection: { _ in },
                refreshLiveActivity: liveActivityRefresh,
                recordSuccessfulConnection: { _ in },
                publishDetectedSystem: { _, _ in },
                noteTerminalSessionEnded: { _ in }
            ),
            remoteMosh: UnavailableTerminalRemoteMoshService(),
            eternalTerminalRuntime: .testing
        )
    }
}

private actor UnavailableTerminalRemoteMoshService: TerminalRemoteMoshServicing {
    func installMoshServer(using client: SSHClient) async throws {
        throw SSHError.notConnected
    }
}
#endif
