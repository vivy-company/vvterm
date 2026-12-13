import Combine
import ETSession
import Foundation
import Testing
@testable import VVTerm

extension TerminalTabManagerDependencyIsolationTests {
    @Test
    func independentManagersRouteEffectsAndRuntimeServicesOnlyToTheirOwners() async throws {
        let firstNetwork = PassthroughSubject<TerminalNetworkReadiness, Never>()
        let secondNetwork = PassthroughSubject<TerminalNetworkReadiness, Never>()
        let firstEffects = TerminalEffectRecorder()
        let secondEffects = TerminalEffectRecorder()
        let firstTmux = RecordingTerminalRemoteTmuxService()
        let secondTmux = RecordingTerminalRemoteTmuxService()
        let firstMosh = RecordingTerminalRemoteMoshService()
        let secondMosh = RecordingTerminalRemoteMoshService()
        let first = makeManager(
            network: firstNetwork,
            effects: firstEffects,
            remoteSessions: firstTmux,
            remoteMosh: firstMosh,
            deviceID: "first-device"
        )
        let second = makeManager(
            network: secondNetwork,
            effects: secondEffects,
            remoteSessions: secondTmux,
            remoteMosh: secondMosh,
            deviceID: "second-device"
        )

        firstNetwork.send(.ready)
        #expect(first.reconnectCoordinator.currentNetworkReadiness == .ready)
        #expect(second.reconnectCoordinator.currentNetworkReadiness == .unknown)

        firstEffects.authorizeResult = false
        do {
            _ = try await first.openTab(for: makeServer())
            Issue.record("The injected access denial should stop the tab open")
        } catch {
            #expect(firstEffects.authorizationRequests.count == 1)
        }
        #expect(first.sessionState.serverIdsWithTabs.isEmpty)
        #expect(secondEffects.authorizationRequests.isEmpty)

        let tab = TerminalTab(serverId: UUID(), title: "First manager")
        install(tab, in: first)
        #expect(first.splitRight(
            tab: tab,
            paneId: tab.rootPaneId,
            hasProAccess: true
        ) != nil)
        first.updatePaneState(tab.rootPaneId, connectionState: .connected)

        let client = SSHClient.testing()
        let startToken = try #require(
            first.transportCoordinator.beginShellStart(for: tab.rootPaneId, client: client)
        )
        #expect(await first.transportCoordinator.registerSSHClient(
            client,
            shellId: UUID(),
            startToken: startToken,
            for: tab.rootPaneId,
            serverId: tab.serverId
        ))
        first.remoteSessionCoordinator.setAttachment(
            for: tab.rootPaneId,
            identifier: try! RemoteSessionIdentifier(
                backendIdentifier: .tmux,
                validating: "first-session"
            ),
            ownership: .managed
        )

        try await first.transportCoordinator.installMoshServer(for: tab.rootPaneId)
        first.remoteSessionCoordinator.killIfNeeded(for: tab.rootPaneId)
        #expect(await waitUntil {
            await firstTmux.killedSessionIdentifiers().map(\.rawValue) == ["first-session"]
        })
        await first.transportCoordinator.unregisterSSHClient(for: tab.rootPaneId)
        first.closeTab(tab)

        #expect(firstEffects.liveActivityRefreshCount > 1)
        #expect(firstEffects.successfulConnections == [tab.rootPaneId])
        #expect(firstEffects.sessionEndStates == [false])
        #expect(secondEffects.liveActivityRefreshCount == 1)
        #expect(secondEffects.successfulConnections.isEmpty)
        #expect(secondEffects.sessionEndStates.isEmpty)
        #expect(await firstMosh.installCount() == 1)
        #expect(await secondMosh.installCount() == 0)
        #expect(await secondTmux.killedSessionIdentifiers().isEmpty)
        #expect(
            try! first.remoteSessionCoordinator.resolver.managedIdentifier(
                for: tab.rootPaneId,
                serverID: tab.serverId,
                backendIdentifier: .tmux
            ) != second.remoteSessionCoordinator.resolver.managedIdentifier(
                for: tab.rootPaneId,
                serverID: tab.serverId,
                backendIdentifier: .tmux
            )
        )

        await first.resetForTesting()
        await second.resetForTesting()
    }

    func makeManager(
        network: PassthroughSubject<TerminalNetworkReadiness, Never>,
        effects: TerminalEffectRecorder,
        remoteSessions: any TerminalRemoteSessionServicing,
        remoteMosh: RecordingTerminalRemoteMoshService,
        startupAction: RemoteShellStartupAction? = nil,
        remoteSessionEnabled: Bool = false,
        startupBehavior: RemoteSessionStartupBehavior = .plainShell,
        deviceID: String
    ) -> TerminalTabManager {
        TerminalTabManager(
            snapshotStore: DependencyTestSnapshotStore(),
            dependencies: TerminalTabManagerDependencies(
                sshClientFactory: .testing(),
                networkReadiness: TerminalNetworkReadinessSource(
                    initial: .unknown,
                    updates: network.eraseToAnyPublisher()
                ),
                applicationIsActive: { true },
                appLock: TerminalAppLockSource(
                    initialIsLocked: false,
                    updates: Empty<Bool, Never>().eraseToAnyPublisher()
                ),
                effects: effects.effects(),
                remoteMosh: remoteMosh,
                eternalTerminalRuntime: .testing
            ),
            remoteSessionConfiguration: TerminalRemoteSessionConfiguration(
                deviceID: deviceID,
                enabledByDefault: { remoteSessionEnabled },
                backendIdentifierByDefault: { .tmux },
                startupBehaviorByDefault: { startupBehavior },
                serverSettings: { _ in
                    TerminalRemoteSessionConfiguration.ServerSettings(
                        name: "Test Server",
                        enabledOverride: remoteSessionEnabled,
                        backendIdentifier: .tmux,
                        startupBehaviorOverride: startupBehavior,
                        startupAction: startupAction
                    )
                },
                themeStyle: { TerminalRemoteSessionLiveComposition.themeStyle(for: nil) }
            ),
            remoteSessions: remoteSessions,
            terminalSurfaceStore: GhosttyTerminalSurfaceStore(),
            eternalTerminalResumeStore: DependencyTestETResumeStore(),
            moshRecovery: UnavailableTerminalMoshRecoveryService()
        )
    }

    func install(_ tab: TerminalTab, in manager: TerminalTabManager) {
        manager.sessionState.install(tab, paneState: TerminalPaneState(
            paneId: tab.rootPaneId,
            tabId: tab.id,
            serverId: tab.serverId
        ), select: true)
        manager.updatePaneState(tab.rootPaneId, connectionState: .disconnected)
    }

    func makeServer() -> Server {
        Server(
            workspaceId: UUID(),
            name: "Denied",
            host: "example.invalid",
            username: "test"
        )
    }

    private func waitUntil(
        _ condition: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while clock.now < deadline {
            if await condition() {
                return true
            }
            await Task.yield()
        }
        return await condition()
    }
}
