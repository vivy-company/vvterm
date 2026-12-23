import Combine
import ETSession
import Foundation
import Testing
@testable import VVTerm

@MainActor
final class DependencyTestSnapshotStore: TerminalTabSnapshotStoring {
    private var data: Data?

    func loadSnapshotData() -> Data? {
        data
    }

    func saveSnapshotData(_ data: Data) {
        self.data = data
    }

    func removeSnapshotData() {
        data = nil
    }
}

final class DependencyTestETResumeStore: EternalTerminalResumeStoring, @unchecked Sendable {
    func credentials(for paneId: UUID) throws -> EternalTerminalResumeCredentials? { nil }
    func checkpoint(for paneId: UUID) throws -> ETSessionCheckpoint? { nil }
    func hasCheckpoint(for paneId: UUID) -> Bool { false }
    func save(_ credentials: EternalTerminalResumeCredentials, for paneId: UUID) throws {}
    func replaceCheckpoint(with data: Data, for paneId: UUID) throws -> FileHandle? { nil }
    func deleteResumeState(for paneId: UUID) throws {}
}

actor TerminalAuthorizationGate {
    private var continuation: CheckedContinuation<Bool, Never>?

    func wait() async -> Bool {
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

    func resolve(_ result: Bool) {
        continuation?.resume(returning: result)
        continuation = nil
    }
}

@MainActor
final class TerminalEffectRecorder {
    var authorizeResult = true
    var allowNewTab = true
    var authorizationGate: TerminalAuthorizationGate?
    private(set) var authorizationRequests: [UUID] = []
    private(set) var initialConnectionPreparations: [UUID] = []
    private(set) var liveActivityRefreshCount = 0
    private(set) var successfulConnections: [UUID] = []
    private(set) var detectedSystems: [(UUID, RemoteSystemIdentity)] = []
    private(set) var sessionEndStates: [Bool] = []

    func effects() -> TerminalSessionApplicationEffects {
        TerminalSessionApplicationEffects(
            authorizeServer: { [self] server in
                authorizationRequests.append(server.id)
                if let authorizationGate {
                    return await authorizationGate.wait()
                }
                return authorizeResult
            },
            validateTabAccess: { [self] _, _ in
                guard allowNewTab else { throw SessionListActions.OpenError.tabLimit }
            },
            prepareInitialConnection: { [self] server in
                initialConnectionPreparations.append(server.id)
            },
            refreshLiveActivity: { [self] _ in
                liveActivityRefreshCount += 1
            },
            recordSuccessfulConnection: { [self] id in
                successfulConnections.append(id)
            },
            publishDetectedSystem: { [self] server, identity in
                detectedSystems.append((server.id, identity))
            },
            noteTerminalSessionEnded: { [self] otherTerminalsActive in
                sessionEndStates.append(otherTerminalsActive)
            }
        )
    }
}

actor RecordingTerminalRemoteTmuxService {
    nonisolated let backendMetadata = [RemoteSessionBackendMetadata(
        identifier: .tmux,
        displayName: "tmux",
        installationGuideURL: URL(string: "https://github.com/tmux/tmux/wiki/Installing")!,
        managedStartupCommandSupport: .supported
    )]
    private var killedSessions: [RemoteSessionIdentifier] = []
    private var availabilityProbes = 0
    private var cleanupKeepSets: [Set<RemoteSessionIdentifier>] = []
    private var requests: [RemoteSessionLaunchRequest] = []
    private var directoryRequests = 0
    private let availabilityResult: RemoteSessionAvailability
    private let readDirectory: @Sendable () async -> String?
    private var failNextCleanup: Bool

    init(
        availabilityResult: RemoteSessionAvailability = .unsupportedEnvironment,
        readDirectory: @escaping @Sendable () async -> String? = { nil },
        failNextCleanup: Bool = false
    ) {
        self.availabilityResult = availabilityResult
        self.readDirectory = readDirectory
        self.failNextCleanup = failNextCleanup
    }

    func killedSessionIdentifiers() -> [RemoteSessionIdentifier] {
        killedSessions
    }

    func availabilityProbeCount() -> Int {
        availabilityProbes
    }

    func lastCleanupKeepSet() -> Set<RemoteSessionIdentifier>? {
        cleanupKeepSets.last
    }

    func launchRequests() -> [RemoteSessionLaunchRequest] {
        requests
    }

    func directoryRequestCount() -> Int { directoryRequests }

    func availability(
        for backendIdentifier: RemoteSessionBackendIdentifier,
        using client: SSHClient
    ) async -> RemoteSessionAvailability {
        availabilityProbes += 1
        return availabilityResult
    }

    func listSessions(
        scope: RemoteSessionListScope,
        using client: SSHClient,
        runtime: RemoteSessionRuntime
    ) async throws -> [RemoteSessionDescriptor] {
        []
    }

    func launchPlan(
        for request: RemoteSessionLaunchRequest,
        runtime: RemoteSessionRuntime
    ) async throws -> RemoteSessionBackendLaunchPlan {
        requests.append(request)
        return RemoteSessionBackendLaunchPlan(
            command: "test-launch",
            presenceProbe: RemoteSessionPresenceProbe(
                command: "test-presence",
                existsMarker: "test-exists",
                missingMarker: "test-missing"
            )
        )
    }

    func killSession(
        _ identifier: RemoteSessionIdentifier,
        using client: SSHClient,
        runtime: RemoteSessionRuntime?
    ) async {
        killedSessions.append(identifier)
    }

    func cleanupSessions(
        keeping identifiers: @escaping @Sendable () async throws -> Set<RemoteSessionIdentifier>,
        using client: SSHClient,
        runtime: RemoteSessionRuntime
    ) async throws {
        if failNextCleanup {
            failNextCleanup = false
            throw SSHCommandExitError(exitStatus: 1)
        }
        cleanupKeepSets.append(try await identifiers())
    }

    func currentWorkingDirectory(
        for attachment: RemoteSessionAttachment,
        using client: SSHClient,
        runtime: RemoteSessionRuntime?
    ) async -> String? {
        directoryRequests += 1
        return await readDirectory()
    }
}

extension RecordingTerminalRemoteTmuxService: TerminalRemoteSessionServicing {}

actor RecordingTerminalRemoteMoshService {
    private var installationCount = 0

    func installCount() -> Int {
        installationCount
    }

    func installMoshServer(using client: SSHClient) async throws {
        installationCount += 1
    }
}

extension RecordingTerminalRemoteMoshService: TerminalRemoteMoshServicing {}
