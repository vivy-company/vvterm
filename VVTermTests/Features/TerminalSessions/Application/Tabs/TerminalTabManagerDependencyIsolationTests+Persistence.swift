import Combine
import ETSession
import Foundation
import Testing
@testable import VVTerm

extension TerminalTabManagerDependencyIsolationTests {
    @Test
    func disabledTmuxProducesPlainStartupPlanWithoutRemoteProbe() async throws {
        let remoteSessions = RecordingTerminalRemoteTmuxService()
        let manager = makeManager(
            network: PassthroughSubject<TerminalNetworkReadiness, Never>(),
            effects: TerminalEffectRecorder(),
            remoteSessions: remoteSessions,
            remoteMosh: RecordingTerminalRemoteMoshService(),
            deviceID: "skip-device"
        )
        let tab = TerminalTab(serverId: UUID(), title: "Skip tmux")
        install(tab, in: manager)
        let client = SSHClient.testing()
        let startToken = try #require(
            manager.transportCoordinator.beginShellStart(for: tab.rootPaneId, client: client)
        )

        let plan = try await manager.remoteSessionCoordinator.startupPlan(
            for: tab.rootPaneId,
            serverID: tab.serverId,
            client: client,
            startToken: startToken
        )

        #expect(plan.command == nil)
        #expect(plan.remoteSessionLifecycle == nil)
        #expect(await remoteSessions.availabilityProbeCount() == 0)
        manager.transportCoordinator.finishShellStart(
            for: tab.rootPaneId,
            client: client,
            startToken: startToken
        )
        await manager.resetForTesting()
    }

    @Test
    func serverStartupActionReplacesPlainShellWithoutRemoteSessionProbe() async throws {
        let remoteSessions = RecordingTerminalRemoteTmuxService()
        let manager = makeManager(
            network: PassthroughSubject<TerminalNetworkReadiness, Never>(),
            effects: TerminalEffectRecorder(),
            remoteSessions: remoteSessions,
            remoteMosh: RecordingTerminalRemoteMoshService(),
            startupAction: try RemoteShellStartupAction(
                command: "cd ~/myproject && printf '%s' \"$(date)\""
            ),
            deviceID: "custom-startup-device"
        )
        let tab = TerminalTab(serverId: UUID(), title: "Custom startup")
        install(tab, in: manager)
        let client = SSHClient.testing()
        let startToken = try #require(
            manager.transportCoordinator.beginShellStart(for: tab.rootPaneId, client: client)
        )

        let plan = try await manager.remoteSessionCoordinator.startupPlan(
            for: tab.rootPaneId,
            serverID: tab.serverId,
            client: client,
            startToken: startToken
        )

        #expect(plan.command == "cd ~/myproject && printf '%s' \"$(date)\"")
        #expect(plan.remoteSessionLifecycle == nil)
        #expect(plan.mayExecuteUserStartupAction)
        #expect(await remoteSessions.availabilityProbeCount() == 0)
        manager.transportCoordinator.finishShellStart(
            for: tab.rootPaneId,
            client: client,
            startToken: startToken
        )
        await manager.resetForTesting()
    }

    @Test(arguments: [ShellTransport.ssh, .mosh, .eternalTerminal])
    func pendingStartupActionAppliesOnlyToANewStandaloneETShell(transport: ShellTransport) async throws {
        let remoteSessions = RecordingTerminalRemoteTmuxService()
        let manager = makeManager(
            network: PassthroughSubject<TerminalNetworkReadiness, Never>(),
            effects: TerminalEffectRecorder(),
            remoteSessions: remoteSessions,
            remoteMosh: RecordingTerminalRemoteMoshService(),
            startupAction: try RemoteShellStartupAction(command: "tmux attach"),
            deviceID: "pending-custom-startup-device"
        )
        let tab = TerminalTab(serverId: UUID(), title: "Pending custom startup")
        install(tab, in: manager)
        manager.sessionState.updatePane(tab.rootPaneId) {
            $0.startupActionReplayPending = true
        }
        let client = SSHClient.testing()
        let startToken = try #require(
            manager.transportCoordinator.beginShellStart(for: tab.rootPaneId, client: client)
        )

        let plan = try await manager.remoteSessionCoordinator.startupPlan(
            for: tab.rootPaneId,
            serverID: tab.serverId,
            client: client,
            startToken: startToken,
            transport: transport
        )

        #expect(plan.command == (transport == .eternalTerminal ? "tmux attach" : nil))
        #expect(plan.mayExecuteUserStartupAction == (transport == .eternalTerminal))
        #expect(manager.sessionState.paneState(for: tab.rootPaneId)?.startupActionReplayPending == true)
        #expect(await remoteSessions.availabilityProbeCount() == 0)
        manager.transportCoordinator.finishShellStart(
            for: tab.rootPaneId,
            client: client,
            startToken: startToken
        )
        await manager.resetForTesting()
    }

    @Test
    func persistentStartupCommandDoesNotRunWhenSessionCannotBeCreated() async throws {
        let remoteSessions = RecordingTerminalRemoteTmuxService()
        let manager = makeManager(
            network: PassthroughSubject<TerminalNetworkReadiness, Never>(),
            effects: TerminalEffectRecorder(),
            remoteSessions: remoteSessions,
            remoteMosh: RecordingTerminalRemoteMoshService(),
            startupAction: try RemoteShellStartupAction(command: "touch /tmp/must-not-run"),
            remoteSessionEnabled: true,
            deviceID: "unavailable-persistent-session"
        )
        let tab = TerminalTab(serverId: UUID(), title: "Unavailable persistence")
        install(tab, in: manager)
        let client = SSHClient.testing()
        let startToken = try #require(
            manager.transportCoordinator.beginShellStart(for: tab.rootPaneId, client: client)
        )

        let plan = try await manager.remoteSessionCoordinator.startupPlan(
            for: tab.rootPaneId,
            serverID: tab.serverId,
            client: client,
            startToken: startToken
        )

        #expect(plan.command == nil)
        #expect(plan.remoteSessionLifecycle == nil)
        #expect(await remoteSessions.availabilityProbeCount() == 1)
        manager.transportCoordinator.finishShellStart(
            for: tab.rootPaneId,
            client: client,
            startToken: startToken
        )
        await manager.resetForTesting()
    }

    @Test
    func persistentSessionRejectsSavedSessionManagerCommandBeforeRemoteProbe() async throws {
        let remoteSessions = RecordingTerminalRemoteTmuxService()
        let manager = makeManager(
            network: PassthroughSubject<TerminalNetworkReadiness, Never>(),
            effects: TerminalEffectRecorder(),
            remoteSessions: remoteSessions,
            remoteMosh: RecordingTerminalRemoteMoshService(),
            startupAction: try RemoteShellStartupAction(command: "zmx attach main"),
            remoteSessionEnabled: true,
            deviceID: "conflicting-session-command"
        )
        let tab = TerminalTab(serverId: UUID(), title: "Conflicting session command")
        install(tab, in: manager)
        let client = SSHClient.testing()
        let startToken = try #require(
            manager.transportCoordinator.beginShellStart(for: tab.rootPaneId, client: client)
        )

        do {
            _ = try await manager.remoteSessionCoordinator.startupPlan(
                for: tab.rootPaneId,
                serverID: tab.serverId,
                client: client,
                startToken: startToken
            )
            Issue.record("Expected a persistent-session startup command conflict")
        } catch SSHError.persistentSessionStartupCommandConflict {
            // Expected.
        } catch {
            Issue.record("Expected the conflict error, got \(error)")
        }

        #expect(await remoteSessions.availabilityProbeCount() == 0)
        manager.transportCoordinator.finishShellStart(
            for: tab.rootPaneId,
            client: client,
            startToken: startToken
        )
        await manager.resetForTesting()
    }

    @Test(arguments: [ShellTransport.ssh, .eternalTerminal])
    func persistentStartupCommandRunsForCreateButNotReconnect(transport: ShellTransport) async throws {
        let probe = RemoteSessionProbe(
            backendIdentifier: .tmux,
            executable: try RemoteSessionExecutable(validating: "/usr/bin/tmux"),
            implementationVariant: "unix-tmux",
            rawVersion: "3.5",
            semanticVersion: RemoteSessionSemanticVersion("3.5"),
            shellFamily: .posix,
            shellExecutable: "/bin/sh"
        )
        let remoteSessions = RecordingTerminalRemoteTmuxService(
            availabilityResult: .available(probe)
        )
        let command = "cd ~/myproject && printf ready"
        let manager = makeManager(
            network: PassthroughSubject<TerminalNetworkReadiness, Never>(),
            effects: TerminalEffectRecorder(),
            remoteSessions: remoteSessions,
            remoteMosh: RecordingTerminalRemoteMoshService(),
            startupAction: try RemoteShellStartupAction(command: command),
            remoteSessionEnabled: true,
            startupBehavior: .createManaged,
            deviceID: "create-only-command"
        )
        let tab = TerminalTab(serverId: UUID(), title: "Create only")
        install(tab, in: manager)

        let firstClient = SSHClient.testing()
        let firstToken = try #require(
            manager.transportCoordinator.beginShellStart(
                for: tab.rootPaneId,
                client: firstClient
            )
        )
        let createPlan = try await manager.remoteSessionCoordinator.startupPlan(
            for: tab.rootPaneId,
            serverID: tab.serverId,
            client: firstClient,
            startToken: firstToken,
            transport: transport
        )
        manager.transportCoordinator.finishShellStart(
            for: tab.rootPaneId,
            client: firstClient,
            startToken: firstToken
        )

        manager.remoteSessionCoordinator.confirmManagedSession(for: tab.rootPaneId)
        let reconnectClient = SSHClient.testing()
        let reconnectToken = try #require(
            manager.transportCoordinator.beginShellStart(
                for: tab.rootPaneId,
                client: reconnectClient
            )
        )
        let reconnectPlan = try await manager.remoteSessionCoordinator.startupPlan(
            for: tab.rootPaneId,
            serverID: tab.serverId,
            client: reconnectClient,
            startToken: reconnectToken,
            transport: transport
        )

        let requests = await remoteSessions.launchRequests()
        #expect(requests.count == 2)
        let firstRequest = try #require(requests.first)
        let lastRequest = try #require(requests.last)
        if case .ensureManaged(_, let initialCommand) = firstRequest.intent {
            #expect(initialCommand == command)
        } else {
            Issue.record("Expected the first launch to ensure a managed session")
        }
        if case .attach(let attachment) = lastRequest.intent {
            #expect(attachment.ownership == .managed)
        } else {
            Issue.record("Expected reconnect to attach the existing managed session")
        }
        #expect(createPlan.mayExecuteUserStartupAction)
        #expect(reconnectPlan.command != nil)
        #expect(!reconnectPlan.mayExecuteUserStartupAction)
        manager.transportCoordinator.finishShellStart(
            for: tab.rootPaneId,
            client: reconnectClient,
            startToken: reconnectToken
        )
        await manager.resetForTesting()
    }
}
