import Foundation
import Testing
@testable import VVTerm

actor ServerConnectionTesterFake {
    private var continuations: [CheckedContinuation<ServerConnectionTestResult, Never>] = []

    func test(server: Server, credentials: ServerCredentials) async -> ServerConnectionTestResult {
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func waitForCallCount(_ count: Int) async -> Bool {
        for _ in 0..<2_000 {
            if continuations.count >= count { return true }
            await Task.yield()
        }
        return continuations.count >= count
    }

    func complete(call index: Int, with result: ServerConnectionTestResult) {
        continuations[index].resume(returning: result)
    }
}

extension ServerConnectionTesterFake: ServerConnectionTesting {}

actor WakeOnLANMACAddressResolverFake {
    private(set) var callCount = 0
    private let address: WakeOnLANMACAddress
    private let fails: Bool

    init(
        address: WakeOnLANMACAddress = try! WakeOnLANMACAddress("00:11:22:33:44:55"),
        fails: Bool = false
    ) {
        self.address = address
        self.fails = fails
    }

    func resolveMACAddress(
        for server: Server,
        credentials: ServerCredentials
    ) async throws -> WakeOnLANMACAddress {
        callCount += 1
        if fails {
            throw WakeOnLANMACAddressResolutionError.addressNotFound
        }
        return address
    }
}

extension WakeOnLANMACAddressResolverFake: WakeOnLANMACAddressResolving {}

final class ServerHostKeyRepositoryFake: ServerHostKeyRepository, @unchecked Sendable {
    private let lock = NSLock()
    private let challenge: KnownHostsManager.Challenge?
    private let approvalResult: Bool
    private var approvedAtStorage: Date?
    private var rejectedStorage: KnownHostsManager.Challenge?

    init(
        challenge: KnownHostsManager.Challenge? = nil,
        approvalResult: Bool = true
    ) {
        self.challenge = challenge
        self.approvalResult = approvalResult
    }

    var approvedAt: Date? {
        lock.withLock { approvedAtStorage }
    }

    var rejectedChallenge: KnownHostsManager.Challenge? {
        lock.withLock { rejectedStorage }
    }

    func pendingChallenge(for host: String, port: Int, now: Date) -> KnownHostsManager.Challenge? {
        challenge
    }

    func approve(_ challenge: KnownHostsManager.Challenge, now: Date) -> Bool {
        lock.withLock { approvedAtStorage = now }
        return approvalResult
    }

    func reject(_ challenge: KnownHostsManager.Challenge) {
        lock.withLock { rejectedStorage = challenge }
    }
}

final class ServerOperationIDSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var remainingIDs: [UUID]

    init(_ ids: [UUID]) {
        remainingIDs = ids
    }

    func next() -> UUID {
        lock.withLock {
            precondition(!remainingIDs.isEmpty, "Missing test operation ID")
            return remainingIDs.removeFirst()
        }
    }
}

@MainActor
final class ServerMutationRepositoryGate: ServerMutationRepository {
    private var continuation: CheckedContinuation<Server, Error>?
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var startedMutation: ServerMutation?

    func validate(_ mutation: ServerMutation, hasProAccess: Bool) throws {}

    func server(id: UUID) -> Server? {
        nil
    }

    func apply(
        _ mutation: ServerMutation,
        credentials: ServerCredentials
    ) async throws -> Server {
        startedMutation = mutation
        let waiters = startWaiters
        startWaiters.removeAll(keepingCapacity: false)
        waiters.forEach { $0.resume() }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilStarted() async {
        if continuation != nil { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func succeed(with server: Server) {
        continuation?.resume(returning: server)
        continuation = nil
    }
}

@MainActor
private final class ServerCredentialStoreStub: ServerCredentialTransactionRepository {
    func storeCredentials(_ credentials: ServerCredentials, for server: Server) throws {}

    func getCredentials(for server: Server) throws -> ServerCredentials {
        ServerCredentials(serverId: server.id)
    }

    func deleteCredentials(for serverID: UUID) throws {}
}

@MainActor
final class ServerFormCredentialLoaderStub: ServerFormCredentialLoading {
    func loadFormCredentials(for server: Server?) async throws -> ServerFormCredentialLoad {
        ServerFormCredentialLoad(storedKeys: [], savedCredentials: .notRequested)
    }

    func loadStoredKey(_ entry: SSHKeyEntry) async throws -> ServerFormStoredKeyLoad {
        ServerFormStoredKeyLoad(
            id: entry.id,
            privateKey: nil,
            passphrase: nil,
            publicKey: entry.publicKey ?? ""
        )
    }
}

@MainActor
final class ControlledServerFormCredentialLoader: ServerFormCredentialLoading {
    private struct FormLoadRequest {
        let server: Server?
        let continuation: CheckedContinuation<ServerFormCredentialLoad, Error>
    }

    private struct StoredKeyLoadRequest {
        let entry: SSHKeyEntry
        let continuation: CheckedContinuation<ServerFormStoredKeyLoad, Error>
    }

    private var formLoadRequests: [FormLoadRequest] = []
    private var storedKeyLoadRequests: [StoredKeyLoadRequest] = []

    func loadFormCredentials(for server: Server?) async throws -> ServerFormCredentialLoad {
        try await withCheckedThrowingContinuation { continuation in
            formLoadRequests.append(FormLoadRequest(server: server, continuation: continuation))
        }
    }

    func loadStoredKey(_ entry: SSHKeyEntry) async throws -> ServerFormStoredKeyLoad {
        try await withCheckedThrowingContinuation { continuation in
            storedKeyLoadRequests.append(
                StoredKeyLoadRequest(entry: entry, continuation: continuation)
            )
        }
    }

    func waitForFormLoadCallCount(_ count: Int) async -> Bool {
        await waitUntil { formLoadRequests.count >= count }
    }

    func waitForStoredKeyLoadCallCount(_ count: Int) async -> Bool {
        await waitUntil { storedKeyLoadRequests.count >= count }
    }

    func completeFormLoad(
        call index: Int,
        with result: ServerFormCredentialLoad
    ) {
        formLoadRequests[index].continuation.resume(returning: result)
    }

    func completeStoredKeyLoad(
        call index: Int,
        with result: Result<ServerFormStoredKeyLoad, Error>
    ) {
        switch result {
        case .success(let load):
            storedKeyLoadRequests[index].continuation.resume(returning: load)
        case .failure(let error):
            storedKeyLoadRequests[index].continuation.resume(throwing: error)
        }
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<2_000 {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }
}

@MainActor
final class ServerCredentialRepositoryFake: ServerCredentialRepository {
    var storedKeys: [SSHKeyEntry] = []
    var storedKeyData: [UUID: (key: Data, passphrase: String?)] = [:]
    var savedCredentials: ServerCredentials?
    var savedCredentialError: Error?

    func storeCredentials(_ credentials: ServerCredentials, for server: Server) throws {}

    func getCredentials(for server: Server) throws -> ServerCredentials {
        if let savedCredentialError { throw savedCredentialError }
        return savedCredentials ?? ServerCredentials(serverId: server.id)
    }

    func deleteCredentials(for serverID: UUID) throws {}

    func getStoredSSHKeys() -> [SSHKeyEntry] {
        storedKeys
    }

    func getStoredSSHKeyData(for id: UUID) throws -> (key: Data, passphrase: String?)? {
        storedKeyData[id]
    }
}

struct ServerCredentialRepositoryTestError: LocalizedError {
    var errorDescription: String? { "Repository failed" }
}
