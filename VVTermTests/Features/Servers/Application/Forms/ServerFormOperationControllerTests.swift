import Foundation
import Testing
@testable import VVTerm

@Suite(.serialized)
@MainActor
struct ServerFormOperationControllerTests {
    @Test
    func credentialLoadPublishesStoredKeyCatalogAndSavedCredentials() async {
        let operationID = UUID(uuidString: "00000000-0000-0000-0000-000000000101")!
        let loader = ControlledServerFormCredentialLoader()
        let controller = makeController(
            credentialLoader: loader,
            connectionTester: ServerConnectionTesterFake(),
            operationIDs: [operationID]
        )
        let key = SSHKeyEntry(name: "Work key")
        let input = makeInput(host: "saved.example.com")
        var savedCredentials = ServerCredentials(serverId: input.server.id)
        savedCredentials.password = "saved-secret"
        var loadedCredentials: ServerCredentials?

        controller.loadFormCredentials(for: input.server) {
            loadedCredentials = $0
        }
        #expect(controller.phase == .loadingCredentials(id: operationID))
        #expect(await loader.waitForFormLoadCallCount(1))
        loader.completeFormLoad(
            call: 0,
            with: ServerFormCredentialLoad(
                storedKeys: [key],
                savedCredentials: .loaded(savedCredentials, selectedStoredKeyID: nil)
            )
        )

        #expect(await waitUntil { controller.phase == .idle })
        #expect(controller.storedKeys == [key])
        #expect(loadedCredentials?.password == "saved-secret")
    }

    @Test
    func liveCredentialLoaderMatchesSavedStoredKey() async throws {
        let repository = ServerCredentialRepositoryFake()
        let key = SSHKeyEntry(name: "Matched key", hasPassphrase: true)
        let input = makeInput(host: "key.example.com")
        var server = input.server
        server.authMethod = .sshKeyWithPassphrase
        let privateKey = Data("private-key".utf8)
        var credentials = ServerCredentials(serverId: server.id)
        credentials.privateKey = privateKey
        credentials.passphrase = "secret"
        repository.storedKeys = [key]
        repository.storedKeyData[key.id] = (privateKey, "secret")
        repository.savedCredentials = credentials

        let load = try await ServerFormCredentialLoader(repository: repository)
            .loadFormCredentials(for: server)

        #expect(load.storedKeys == [key])
        guard case .loaded(let loadedCredentials, let selectedStoredKeyID) = load.savedCredentials else {
            Issue.record("Saved credentials did not load")
            return
        }
        #expect(loadedCredentials.privateKey == privateKey)
        #expect(selectedStoredKeyID == key.id)
    }

    @Test
    func savedCredentialFailureKeepsTheStoredKeyCatalogVisible() async throws {
        let repository = ServerCredentialRepositoryFake()
        let key = SSHKeyEntry(name: "Available key")
        repository.storedKeys = [key]
        repository.savedCredentialError = ServerCredentialRepositoryTestError()
        let server = makeInput(host: "failure.example.com").server

        let load = try await ServerFormCredentialLoader(repository: repository)
            .loadFormCredentials(for: server)

        #expect(load.storedKeys == [key])
        guard case .failed(let message) = load.savedCredentials else {
            Issue.record("Repository failure was not preserved")
            return
        }
        #expect(message == "Repository failed")
    }

    @Test
    func replacementRejectsTheCancelledCredentialLoadsLateCompletion() async {
        let firstOperationID = UUID(uuidString: "00000000-0000-0000-0000-000000000102")!
        let secondOperationID = UUID(uuidString: "00000000-0000-0000-0000-000000000103")!
        let loader = ControlledServerFormCredentialLoader()
        let controller = makeController(
            credentialLoader: loader,
            connectionTester: ServerConnectionTesterFake(),
            operationIDs: [firstOperationID, secondOperationID]
        )
        let firstKey = SSHKeyEntry(name: "First")
        let secondKey = SSHKeyEntry(name: "Second")
        var callbackCount = 0

        controller.loadFormCredentials(for: nil) { _ in callbackCount += 1 }
        #expect(await loader.waitForFormLoadCallCount(1))
        controller.loadFormCredentials(for: nil) { _ in callbackCount += 1 }
        #expect(await loader.waitForFormLoadCallCount(2))

        loader.completeFormLoad(
            call: 0,
            with: ServerFormCredentialLoad(
                storedKeys: [firstKey],
                savedCredentials: .notRequested
            )
        )
        for _ in 0..<20 { await Task.yield() }
        #expect(controller.phase == .loadingCredentials(id: secondOperationID))
        #expect(controller.storedKeys.isEmpty)

        loader.completeFormLoad(
            call: 1,
            with: ServerFormCredentialLoad(
                storedKeys: [secondKey],
                savedCredentials: .notRequested
            )
        )
        #expect(await waitUntil { controller.phase == .idle })
        #expect(controller.storedKeys == [secondKey])
        #expect(callbackCount == 0)
    }

    @Test
    func credentialIntentRejectsLateInitialCredentialCompletion() async {
        let operationID = UUID(uuidString: "00000000-0000-0000-0000-000000000108")!
        let loader = ControlledServerFormCredentialLoader()
        let controller = makeController(
            credentialLoader: loader,
            connectionTester: ServerConnectionTesterFake(),
            operationIDs: [operationID]
        )
        let lateKey = SSHKeyEntry(name: "Late")
        var loadedCredentials: ServerCredentials?

        controller.loadFormCredentials(for: makeInput(host: "edit.example.com").server) {
            loadedCredentials = $0
        }
        #expect(await loader.waitForFormLoadCallCount(1))
        controller.invalidateCredentialLoading()
        loader.completeFormLoad(
            call: 0,
            with: ServerFormCredentialLoad(
                storedKeys: [lateKey],
                savedCredentials: .loaded(
                    ServerCredentials(serverId: UUID()),
                    selectedStoredKeyID: lateKey.id
                )
            )
        )
        for _ in 0..<20 { await Task.yield() }

        #expect(controller.phase == .idle)
        #expect(controller.storedKeys.isEmpty)
        #expect(controller.selectedStoredKeyID == nil)
        #expect(loadedCredentials?.serverId == nil)
    }

    @Test
    func connectionTestRejectsLateInitialCredentialCompletion() async {
        let credentialOperationID = UUID(uuidString: "00000000-0000-0000-0000-000000000109")!
        let testOperationID = UUID(uuidString: "00000000-0000-0000-0000-000000000110")!
        let loader = ControlledServerFormCredentialLoader()
        let tester = ServerConnectionTesterFake()
        let controller = makeController(
            credentialLoader: loader,
            connectionTester: tester,
            operationIDs: [credentialOperationID, testOperationID]
        )
        let input = makeInput(host: "test.example.com")
        var credentialCallbackCount = 0

        controller.loadFormCredentials(for: input.server) { _ in
            credentialCallbackCount += 1
        }
        #expect(await loader.waitForFormLoadCallCount(1))
        controller.startConnectionTest(
            server: input.server,
            credentials: input.credentials,
            snapshot: input.snapshot
        )
        #expect(await tester.waitForCallCount(1))

        loader.completeFormLoad(
            call: 0,
            with: ServerFormCredentialLoad(
                storedKeys: [SSHKeyEntry(name: "Late")],
                savedCredentials: .loaded(input.credentials, selectedStoredKeyID: nil)
            )
        )
        for _ in 0..<20 { await Task.yield() }

        #expect(controller.phase == .testing(id: testOperationID, snapshot: input.snapshot))
        #expect(controller.storedKeys.isEmpty)
        #expect(credentialCallbackCount == 0)

        await tester.complete(call: 0, with: .success)
        #expect(await waitUntil { controller.phase == .testSucceeded(snapshot: input.snapshot) })
    }

    @Test
    func clearingStoredKeySelectionRejectsLateKeyData() async {
        let catalogOperationID = UUID(uuidString: "00000000-0000-0000-0000-000000000104")!
        let keyOperationID = UUID(uuidString: "00000000-0000-0000-0000-000000000105")!
        let loader = ControlledServerFormCredentialLoader()
        let controller = makeController(
            credentialLoader: loader,
            connectionTester: ServerConnectionTesterFake(),
            operationIDs: [catalogOperationID, keyOperationID]
        )
        let key = SSHKeyEntry(name: "Cancelled")
        var loadedKey: ServerFormStoredKeyLoad?

        controller.loadFormCredentials(for: nil) { _ in }
        #expect(await loader.waitForFormLoadCallCount(1))
        loader.completeFormLoad(
            call: 0,
            with: ServerFormCredentialLoad(
                storedKeys: [key],
                savedCredentials: .notRequested
            )
        )
        #expect(await waitUntil { controller.phase == .idle })

        controller.selectStoredKey(id: key.id) { loadedKey = $0 }
        #expect(await loader.waitForStoredKeyLoadCallCount(1))
        controller.clearStoredKeySelection()
        loader.completeStoredKeyLoad(
            call: 0,
            with: .success(
                ServerFormStoredKeyLoad(
                    id: key.id,
                    privateKey: "late-key",
                    passphrase: nil,
                    publicKey: ""
                )
            )
        )
        for _ in 0..<20 { await Task.yield() }

        #expect(controller.phase == .idle)
        #expect(controller.selectedStoredKeyID == nil)
        #expect(loadedKey?.id == nil)
    }

    @Test
    func storedKeyRepositoryFailureUsesTheStoredKeyFailurePhase() async {
        let catalogOperationID = UUID(uuidString: "00000000-0000-0000-0000-000000000106")!
        let keyOperationID = UUID(uuidString: "00000000-0000-0000-0000-000000000107")!
        let loader = ControlledServerFormCredentialLoader()
        let controller = makeController(
            credentialLoader: loader,
            connectionTester: ServerConnectionTesterFake(),
            operationIDs: [catalogOperationID, keyOperationID]
        )
        let key = SSHKeyEntry(name: "Unreadable")

        controller.loadFormCredentials(for: nil) { _ in }
        #expect(await loader.waitForFormLoadCallCount(1))
        loader.completeFormLoad(
            call: 0,
            with: ServerFormCredentialLoad(
                storedKeys: [key],
                savedCredentials: .notRequested
            )
        )
        #expect(await waitUntil { controller.phase == .idle })

        controller.selectStoredKey(id: key.id) { _ in }
        #expect(await loader.waitForStoredKeyLoadCallCount(1))
        loader.completeStoredKeyLoad(
            call: 0,
            with: .failure(ServerCredentialRepositoryTestError())
        )

        #expect(
            await waitUntil {
                controller.phase == .failed(.storedKeyLoad(message: "Repository failed"))
            }
        )
    }

    @Test
    func replacementRejectsTheCancelledTestsLateCompletion() async {
        let firstOperationID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let secondOperationID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let tester = ServerConnectionTesterFake()
        let controller = makeController(
            connectionTester: tester,
            operationIDs: [firstOperationID, secondOperationID]
        )
        let first = makeInput(host: "first.example.com")
        let second = makeInput(host: "second.example.com")

        controller.startConnectionTest(
            server: first.server,
            credentials: first.credentials,
            snapshot: first.snapshot
        )
        #expect(controller.phase == .testing(id: firstOperationID, snapshot: first.snapshot))
        #expect(await tester.waitForCallCount(1))

        controller.startConnectionTest(
            server: second.server,
            credentials: second.credentials,
            snapshot: second.snapshot
        )
        #expect(await tester.waitForCallCount(2))

        await tester.complete(call: 0, with: .success)
        for _ in 0..<20 { await Task.yield() }

        guard case .testing(let activeID, let activeSnapshot) = controller.phase else {
            Issue.record("The replacement test is no longer active")
            return
        }
        #expect(activeID == secondOperationID)
        #expect(activeSnapshot == second.snapshot)

        let failure = ServerConnectionTestFailure(
            reason: .message("Second failed"),
            requiresCloudflareOverrides: false,
            hostKeyChallenge: nil
        )
        await tester.complete(call: 1, with: .failure(failure))
        #expect(await waitUntil { controller.connectionTestFailure == failure })
        #expect(controller.hasCompletedConnectionTest(for: second.snapshot))
    }

    @Test
    func successfulTestPublishesDetectedSystemOnlyForCurrentRequest() async {
        let firstOperationID = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
        let secondOperationID = UUID(uuidString: "00000000-0000-0000-0000-000000000012")!
        let tester = ServerConnectionTesterFake()
        let controller = makeController(
            connectionTester: tester,
            operationIDs: [firstOperationID, secondOperationID]
        )
        let first = makeInput(host: "first.example.com")
        let second = makeInput(host: "second.example.com")
        let staleIdentity = RemoteSystemIdentity(kind: .ubuntu)
        let currentIdentity = RemoteSystemIdentity(kind: .debian, displayName: "Debian 13")
        var publishedIdentities: [RemoteSystemIdentity] = []

        controller.startConnectionTest(
            server: first.server,
            credentials: first.credentials,
            snapshot: first.snapshot,
            onDetectedSystem: { publishedIdentities.append($0) }
        )
        #expect(await tester.waitForCallCount(1))
        controller.startConnectionTest(
            server: second.server,
            credentials: second.credentials,
            snapshot: second.snapshot,
            onDetectedSystem: { publishedIdentities.append($0) }
        )
        #expect(await tester.waitForCallCount(2))

        await tester.complete(call: 0, with: .successWithDetectedSystem(staleIdentity))
        for _ in 0..<20 { await Task.yield() }
        #expect(publishedIdentities.isEmpty)

        await tester.complete(call: 1, with: .successWithDetectedSystem(currentIdentity))
        #expect(await waitUntil { publishedIdentities == [currentIdentity] })
        #expect(controller.phase == .testSucceeded(snapshot: second.snapshot))
        #expect(controller.hasCompletedConnectionTest(for: second.snapshot))
    }
}
