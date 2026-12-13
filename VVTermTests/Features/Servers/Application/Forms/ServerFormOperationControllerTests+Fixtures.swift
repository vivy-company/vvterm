import Foundation
import Testing
@testable import VVTerm

extension ServerFormOperationControllerTests {
    @Test
    func saveReportsAutomaticMACAddressResolutionFailure() async {
        let operationID = UUID(uuidString: "00000000-0000-0000-0000-000000000007")!
        let resolver = WakeOnLANMACAddressResolverFake(fails: true)
        let mutations = ServerMutationRepositoryGate()
        let controller = makeController(
            connectionTester: ServerConnectionTesterFake(),
            wakeOnLANMACAddressResolver: resolver,
            mutations: mutations,
            operationIDs: [operationID]
        )
        let input = makeInput(host: "offline.example.com")

        controller.save(
            mutation: .update(input.server),
            credentials: input.credentials,
            systemDetection: .skip,
            wakeOnLANPlan: .resolveAutomatically,
            hasProAccess: true,
            authorize: { true },
            onSaved: { _ in }
        )

        #expect(
            await waitUntil {
                controller.phase == .failed(.wakeOnLANUnavailable)
            }
        )
        #expect(mutations.startedMutation == nil)
    }

    @Test
    func cancellationRejectsALateSaveCompletion() async {
        let operationID = UUID(uuidString: "00000000-0000-0000-0000-000000000008")!
        let tester = ServerConnectionTesterFake()
        let mutations = ServerMutationRepositoryGate()
        let controller = makeController(
            connectionTester: tester,
            mutations: mutations,
            operationIDs: [operationID]
        )
        let input = makeInput(host: "save.example.com")
        var savedServer: Server?

        controller.save(
            mutation: .create(input.server),
            credentials: input.credentials,
            systemDetection: .skip,
            wakeOnLANPlan: .clearConfiguration,
            hasProAccess: true,
            authorize: { true },
            onSaved: { savedServer = $0 }
        )
        #expect(controller.phase == .saving(id: operationID))
        await mutations.waitUntilStarted()

        controller.cancel()
        mutations.succeed(with: input.server)
        for _ in 0..<20 { await Task.yield() }

        #expect(controller.phase == .idle)
        #expect(savedServer == nil)
    }

    func makeController(
        credentialLoader: (any ServerFormCredentialLoading)? = nil,
        connectionTester: any ServerConnectionTesting,
        wakeOnLANMACAddressResolver: any WakeOnLANMACAddressResolving = WakeOnLANMACAddressResolverFake(),
        hostKeys: any ServerHostKeyRepository = ServerHostKeyRepositoryFake(),
        mutations: (any ServerMutationRepository)? = nil,
        now: @escaping @Sendable () -> Date = { .distantPast },
        operationIDs: [UUID]
    ) -> ServerFormOperationController {
        let idSequence = ServerOperationIDSequence(operationIDs)
        return ServerFormOperationController(
            credentialLoader: credentialLoader ?? ServerFormCredentialLoaderStub(),
            connectionTester: connectionTester,
            wakeOnLANMACAddressResolver: wakeOnLANMACAddressResolver,
            hostKeys: hostKeys,
            saveUseCase: ServerSaveUseCase(
                mutations: mutations ?? ServerMutationRepositoryGate()
            ),
            now: now,
            makeID: { idSequence.next() }
        )
    }

    func makeInput(
        host: String
    ) -> (server: Server, credentials: ServerCredentials, snapshot: ServerFormModel.ConnectionSnapshot) {
        let workspaceID = UUID()
        let serverID = UUID()
        var form = ServerFormModel(
            workspaceID: workspaceID,
            defaultRemoteSessionEnabled: true,
            defaultRemoteSessionBackendIdentifier: .tmux,
            defaultRemoteSessionStartupBehavior: .createManaged
        )
        form.name = host
        form.host = host
        form.password = "secret"
        return (
            form.makeServer(id: serverID, workspaceID: workspaceID, createdAt: .distantPast),
            form.makeCredentials(serverID: serverID),
            form.connectionSnapshot
        )
    }

    func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<2_000 {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }
}
