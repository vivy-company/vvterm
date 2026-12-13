import Combine
import Foundation

nonisolated enum ServerConnectionTestFailureReason: Equatable, Sendable {
    case message(String)
    case tailscale(String)
    case eternalTerminal(
        failure: EternalTerminalSessionFailure,
        host: String,
        port: Int
    )
    case hostKeyApprovalExpired
}

nonisolated struct ServerConnectionTestFailure: Equatable, Sendable {
    let reason: ServerConnectionTestFailureReason
    let requiresCloudflareOverrides: Bool
    let hostKeyChallenge: KnownHostsManager.Challenge?
}

nonisolated enum ServerConnectionTestResult: Equatable, Sendable {
    case success
    case successWithDetectedSystem(RemoteSystemIdentity)
    case failure(ServerConnectionTestFailure)
    case cancelled
}

nonisolated enum ServerSaveSystemDetection: Equatable, Sendable {
    case skip
    case attempt
}

nonisolated protocol ServerConnectionTesting: Sendable {
    func test(server: Server, credentials: ServerCredentials) async -> ServerConnectionTestResult
}

nonisolated protocol ServerHostKeyRepository: Sendable {
    func pendingChallenge(for host: String, port: Int, now: Date) -> KnownHostsManager.Challenge?
    func approve(_ challenge: KnownHostsManager.Challenge, now: Date) -> Bool
    func reject(_ challenge: KnownHostsManager.Challenge)
}

@MainActor
struct ServerFormDependencies {
    let credentials: any ServerCredentialRepository
    let connectionTester: any ServerConnectionTesting
    let wakeOnLANMACAddressResolver: any WakeOnLANMACAddressResolving
    let hostKeys: any ServerHostKeyRepository
    let remoteSessionBackends: [RemoteSessionBackendMetadata]
    let defaultRemoteSessionEnabled: @MainActor () -> Bool
    let defaultRemoteSessionBackendIdentifier: @MainActor () -> RemoteSessionBackendIdentifier
    let defaultRemoteSessionStartupBehavior: @MainActor () -> RemoteSessionStartupBehavior
    let now: @Sendable () -> Date
    let makeID: @Sendable () -> UUID
}

nonisolated enum ServerFormOperationFailure: Equatable, Sendable {
    case operation(message: String)
    case credentialLoad(message: String)
    case storedKeyLoad(message: String)
    case wakeOnLANUnavailable
}

nonisolated enum ServerFormOperationPhase: Equatable, Sendable {
    case idle
    case loadingCredentials(id: UUID)
    case testing(id: UUID, snapshot: ServerFormModel.ConnectionSnapshot)
    case testSucceeded(snapshot: ServerFormModel.ConnectionSnapshot)
    case testFailed(snapshot: ServerFormModel.ConnectionSnapshot, failure: ServerConnectionTestFailure)
    case saving(id: UUID)
    case failed(ServerFormOperationFailure)
    case requiresUpgrade
}

@MainActor
final class ServerFormOperationController: ObservableObject {
    @Published var phase: ServerFormOperationPhase = .idle
    @Published private(set) var storedKeys: [SSHKeyEntry] = []
    @Published var selectedStoredKeyID: UUID?

    let credentialLoader: any ServerFormCredentialLoading
    let connectionTester: any ServerConnectionTesting
    let wakeOnLANMACAddressResolver: any WakeOnLANMACAddressResolving
    let hostKeys: any ServerHostKeyRepository
    let saveUseCase: ServerSaveUseCase
    let now: @Sendable () -> Date
    let makeID: @Sendable () -> UUID
    var credentialLoadTask: Task<Void, Never>?
    var connectionTestTask: Task<Void, Never>?
    var saveTask: Task<Void, Never>?

    init(
        credentialLoader: any ServerFormCredentialLoading,
        connectionTester: any ServerConnectionTesting,
        wakeOnLANMACAddressResolver: any WakeOnLANMACAddressResolving,
        hostKeys: any ServerHostKeyRepository,
        saveUseCase: ServerSaveUseCase,
        now: @escaping @Sendable () -> Date,
        makeID: @escaping @Sendable () -> UUID
    ) {
        self.credentialLoader = credentialLoader
        self.connectionTester = connectionTester
        self.wakeOnLANMACAddressResolver = wakeOnLANMACAddressResolver
        self.hostKeys = hostKeys
        self.saveUseCase = saveUseCase
        self.now = now
        self.makeID = makeID
    }

    deinit {
        credentialLoadTask?.cancel()
        connectionTestTask?.cancel()
        saveTask?.cancel()
    }

    var isLoadingCredentials: Bool {
        if case .loadingCredentials = phase { return true }
        return false
    }

    var isTestingConnection: Bool {
        if case .testing = phase { return true }
        return false
    }

    var isSaving: Bool {
        if case .saving = phase { return true }
        return false
    }

    var requiresUpgrade: Bool {
        phase == .requiresUpgrade
    }

    var failure: ServerFormOperationFailure? {
        if case .failed(let failure) = phase { return failure }
        return nil
    }

    var connectionTestFailure: ServerConnectionTestFailure? {
        if case .testFailed(_, let failure) = phase { return failure }
        return nil
    }

    var hostKeyChallenge: KnownHostsManager.Challenge? {
        connectionTestFailure?.hostKeyChallenge
    }

    func hasCompletedConnectionTest(for snapshot: ServerFormModel.ConnectionSnapshot) -> Bool {
        switch phase {
        case .testSucceeded(let completedSnapshot),
             .testFailed(let completedSnapshot, _):
            return completedSnapshot == snapshot
        default:
            return false
        }
    }

    func clearPresentation() {
        switch phase {
        case .failed, .requiresUpgrade, .testFailed:
            phase = .idle
        default:
            break
        }
    }

    func resetConnectionTest() {
        connectionTestTask?.cancel()
        connectionTestTask = nil
        switch phase {
        case .testing, .testSucceeded, .testFailed:
            phase = .idle
        default:
            break
        }
    }

    func loadFormCredentials(
        for server: Server?,
        onLoaded: @escaping @MainActor (ServerCredentials) -> Void
    ) {
        replaceCredentialLoad(
            unexpectedFailure: { .credentialLoad(message: $0) }
        ) { [weak self] operationID, loader in
            let result = try await loader.loadFormCredentials(for: server)
            guard !Task.isCancelled else { return }
            guard self?.isCurrentCredentialLoad(operationID) == true else { return }

            self?.storedKeys = result.storedKeys
            switch result.savedCredentials {
            case .notRequested:
                self?.finishCredentialLoad(operationID)
            case .loaded(let credentials, let selectedStoredKeyID):
                self?.selectedStoredKeyID = selectedStoredKeyID
                onLoaded(credentials)
                self?.finishCredentialLoad(operationID)
            case .failed(let message):
                self?.failCredentialLoad(operationID, failure: .credentialLoad(message: message))
            }
        }
    }

    func refreshStoredKeys(
        selecting selectedID: UUID,
        onLoaded: @escaping @MainActor (ServerFormStoredKeyLoad) -> Void
    ) {
        replaceCredentialLoad(
            unexpectedFailure: { .storedKeyLoad(message: $0) }
        ) { [weak self] operationID, loader in
            let result = try await loader.loadFormCredentials(for: nil)
            guard !Task.isCancelled else { return }
            guard self?.isCurrentCredentialLoad(operationID) == true else { return }
            self?.storedKeys = result.storedKeys
            guard let entry = result.storedKeys.first(where: { $0.id == selectedID }) else {
                self?.selectedStoredKeyID = nil
                self?.finishCredentialLoad(operationID)
                return
            }
            try await self?.loadStoredKey(
                entry,
                operationID: operationID,
                loader: loader,
                onLoaded: onLoaded
            )
        }
    }

    func selectStoredKey(
        id: UUID,
        onLoaded: @escaping @MainActor (ServerFormStoredKeyLoad) -> Void
    ) {
        guard let entry = storedKeys.first(where: { $0.id == id }) else { return }
        selectedStoredKeyID = id
        replaceCredentialLoad(
            unexpectedFailure: { .storedKeyLoad(message: $0) }
        ) { [weak self] operationID, loader in
            try await self?.loadStoredKey(
                entry,
                operationID: operationID,
                loader: loader,
                onLoaded: onLoaded
            )
        }
    }

    func clearStoredKeySelection() {
        invalidateCredentialLoading()
        selectedStoredKeyID = nil
    }

    func invalidateCredentialLoading() {
        credentialLoadTask?.cancel()
        credentialLoadTask = nil
        if case .loadingCredentials = phase {
            phase = .idle
        }
    }
}
