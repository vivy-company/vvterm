import Foundation
import Testing
@testable import VVTerm

extension ServerFormOperationControllerTests {
    @Test
    func successfulConnectionKeepsDetectionFailureNonBlocking() async {
        let operationID = UUID(uuidString: "00000000-0000-0000-0000-000000000013")!
        let tester = ServerConnectionTesterFake()
        let controller = makeController(
            connectionTester: tester,
            operationIDs: [operationID]
        )
        let input = makeInput(host: "unknown.example.com")

        controller.startConnectionTest(
            server: input.server,
            credentials: input.credentials,
            snapshot: input.snapshot
        )
        #expect(await tester.waitForCallCount(1))
        await tester.complete(call: 0, with: .success)

        #expect(await waitUntil { controller.phase == .testSucceeded(snapshot: input.snapshot) })
    }

    @Test
    func cancellationRejectsALateConnectionTestCompletion() async {
        let operationID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
        let tester = ServerConnectionTesterFake()
        let controller = makeController(
            connectionTester: tester,
            operationIDs: [operationID]
        )
        let input = makeInput(host: "cancelled.example.com")

        controller.startConnectionTest(
            server: input.server,
            credentials: input.credentials,
            snapshot: input.snapshot
        )
        #expect(await tester.waitForCallCount(1))

        controller.cancel()
        await tester.complete(call: 0, with: .success)
        for _ in 0..<20 { await Task.yield() }

        #expect(controller.phase == .idle)
    }

    @Test
    func hostKeyApprovalUsesTheInjectedClockAndRepository() async {
        let fixedNow = Date(timeIntervalSince1970: 42)
        let challenge = KnownHostsManager.Challenge(
            id: UUID(),
            host: "host.example.com",
            port: 22,
            fingerprint: "SHA256:test",
            keyType: 0,
            keyTypeName: "ssh-ed25519",
            kind: .firstUse,
            createdAt: fixedNow
        )
        let tester = ServerConnectionTesterFake()
        let hostKeys = ServerHostKeyRepositoryFake(challenge: challenge)
        let controller = makeController(
            connectionTester: tester,
            hostKeys: hostKeys,
            now: { fixedNow },
            operationIDs: [UUID(uuidString: "00000000-0000-0000-0000-000000000004")!]
        )
        let input = makeInput(host: challenge.host)
        let failure = ServerConnectionTestFailure(
            reason: .message("Approval required"),
            requiresCloudflareOverrides: false,
            hostKeyChallenge: challenge
        )

        controller.startConnectionTest(
            server: input.server,
            credentials: input.credentials,
            snapshot: input.snapshot
        )
        #expect(await tester.waitForCallCount(1))
        await tester.complete(call: 0, with: .failure(failure))
        #expect(await waitUntil { controller.hostKeyChallenge == challenge })

        #expect(controller.approveHostKeyChallenge())
        #expect(hostKeys.approvedAt == fixedNow)
        #expect(controller.phase == .idle)
    }

    @Test
    func expiredHostKeyApprovalStoresASemanticFailureReason() async {
        let challenge = KnownHostsManager.Challenge(
            id: UUID(),
            host: "expired.example.com",
            port: 22,
            fingerprint: "SHA256:expired",
            keyType: 0,
            keyTypeName: "ssh-ed25519",
            kind: .firstUse,
            createdAt: .distantPast
        )
        let tester = ServerConnectionTesterFake()
        let controller = makeController(
            connectionTester: tester,
            hostKeys: ServerHostKeyRepositoryFake(
                challenge: challenge,
                approvalResult: false
            ),
            operationIDs: [UUID(uuidString: "00000000-0000-0000-0000-000000000005")!]
        )
        let input = makeInput(host: challenge.host)
        let approvalRequired = ServerConnectionTestFailure(
            reason: .message("Approval required"),
            requiresCloudflareOverrides: false,
            hostKeyChallenge: challenge
        )

        controller.startConnectionTest(
            server: input.server,
            credentials: input.credentials,
            snapshot: input.snapshot
        )
        #expect(await tester.waitForCallCount(1))
        await tester.complete(call: 0, with: .failure(approvalRequired))
        #expect(await waitUntil { controller.hostKeyChallenge == challenge })

        #expect(!controller.approveHostKeyChallenge())
        #expect(
            controller.connectionTestFailure?.reason == .hostKeyApprovalExpired
        )
    }

    @Test
    func rejectingHostKeyKeepsTheSnapshotCompletedWithoutRepeatingTheCheck() async {
        let challenge = KnownHostsManager.Challenge(
            id: UUID(),
            host: "rejected.example.com",
            port: 22,
            fingerprint: "SHA256:rejected",
            keyType: 0,
            keyTypeName: "ssh-ed25519",
            kind: .firstUse,
            createdAt: .now
        )
        let tester = ServerConnectionTesterFake()
        let hostKeys = ServerHostKeyRepositoryFake(challenge: challenge)
        let controller = makeController(
            connectionTester: tester,
            hostKeys: hostKeys,
            operationIDs: [UUID()]
        )
        let input = makeInput(host: challenge.host)
        let failure = ServerConnectionTestFailure(
            reason: .message("Approval required"),
            requiresCloudflareOverrides: false,
            hostKeyChallenge: challenge
        )

        controller.startConnectionTest(
            server: input.server,
            credentials: input.credentials,
            snapshot: input.snapshot
        )
        #expect(await tester.waitForCallCount(1))
        await tester.complete(call: 0, with: .failure(failure))
        #expect(await waitUntil { controller.hostKeyChallenge == challenge })

        controller.rejectHostKeyChallenge()

        #expect(hostKeys.rejectedChallenge == challenge)
        #expect(controller.hostKeyChallenge == nil)
        #expect(controller.hasCompletedConnectionTest(for: input.snapshot))
    }

    @Test
    func saveDetectionPersistsIdentityWithoutChangingManualIcon() async throws {
        let operationID = UUID(uuidString: "00000000-0000-0000-0000-000000000014")!
        let tester = ServerConnectionTesterFake()
        let mutations = ServerMutationRepositoryGate()
        let controller = makeController(
            connectionTester: tester,
            mutations: mutations,
            operationIDs: [operationID]
        )
        let input = makeInput(host: "detected-on-save.example.com")
        var server = input.server
        server.iconSelection = .custom(.database)
        let identity = RemoteSystemIdentity(
            kind: .nixOS,
            displayName: "NixOS 26.05"
        )
        var savedServer: Server?

        controller.save(
            mutation: .update(server),
            credentials: input.credentials,
            systemDetection: .attempt,
            wakeOnLANPlan: .clearConfiguration,
            hasProAccess: true,
            authorize: { true },
            onSaved: { savedServer = $0 }
        )
        #expect(await tester.waitForCallCount(1))
        await tester.complete(call: 0, with: .successWithDetectedSystem(identity))
        await mutations.waitUntilStarted()

        let preparedServer = try #require(mutations.startedMutation?.server)
        #expect(preparedServer.detectedSystemIdentity == identity)
        #expect(preparedServer.iconSelection == .custom(.database))
        mutations.succeed(with: preparedServer)
        #expect(await waitUntil { savedServer == preparedServer })
    }

    @Test
    func saveDetectionFailureDoesNotBlockPersistence() async throws {
        let operationID = UUID(uuidString: "00000000-0000-0000-0000-000000000015")!
        let tester = ServerConnectionTesterFake()
        let mutations = ServerMutationRepositoryGate()
        let controller = makeController(
            connectionTester: tester,
            mutations: mutations,
            operationIDs: [operationID]
        )
        let input = makeInput(host: "offline-on-save.example.com")
        let failure = ServerConnectionTestFailure(
            reason: .message("Offline"),
            requiresCloudflareOverrides: false,
            hostKeyChallenge: nil
        )
        var savedServer: Server?

        controller.save(
            mutation: .create(input.server),
            credentials: input.credentials,
            systemDetection: .attempt,
            wakeOnLANPlan: .clearConfiguration,
            hasProAccess: true,
            authorize: { true },
            onSaved: { savedServer = $0 }
        )
        #expect(await tester.waitForCallCount(1))
        await tester.complete(call: 0, with: .failure(failure))
        await mutations.waitUntilStarted()

        let preparedServer = try #require(mutations.startedMutation?.server)
        #expect(preparedServer.detectedSystemIdentity == nil)
        mutations.succeed(with: preparedServer)
        #expect(await waitUntil { savedServer == preparedServer })
    }

    @Test
    func saveResolvesAndPersistsTheMACAddressWhenEnablingWakeOnLAN() async throws {
        let operationID = UUID(uuidString: "00000000-0000-0000-0000-000000000006")!
        let resolver = WakeOnLANMACAddressResolverFake(
            address: try WakeOnLANMACAddress("AA:BB:CC:DD:EE:FF")
        )
        let mutations = ServerMutationRepositoryGate()
        let controller = makeController(
            connectionTester: ServerConnectionTesterFake(),
            wakeOnLANMACAddressResolver: resolver,
            mutations: mutations,
            operationIDs: [operationID]
        )
        let input = makeInput(host: "192.168.1.10")
        var savedServer: Server?

        controller.save(
            mutation: .update(input.server),
            credentials: input.credentials,
            systemDetection: .skip,
            wakeOnLANPlan: .resolveAutomatically,
            hasProAccess: true,
            authorize: { true },
            onSaved: { savedServer = $0 }
        )
        await mutations.waitUntilStarted()

        let preparedServer = try #require(mutations.startedMutation?.server)
        #expect(
            preparedServer.wakeOnLANConfiguration?.macAddress.canonicalValue
                == "AA:BB:CC:DD:EE:FF"
        )
        #expect(await resolver.callCount == 1)

        mutations.succeed(with: preparedServer)
        #expect(await waitUntil { savedServer == preparedServer })
    }
}
