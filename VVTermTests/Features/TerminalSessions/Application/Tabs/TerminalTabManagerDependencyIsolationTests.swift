import Combine
import ETSession
import Foundation
import Testing
@testable import VVTerm

@Suite(.serialized)
@MainActor
struct TerminalTabManagerDependencyIsolationTests {
    enum DirectoryRefreshOutcome: CaseIterable {
        case apply
        case cancel
        case newerLocalDirectory
    }

    @Test(arguments: DirectoryRefreshOutcome.allCases)
    func directoryRefreshRespectsItsOwnerAndNewerUpdates(_ outcome: DirectoryRefreshOutcome) async throws {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        let remoteSessions = RecordingTerminalRemoteTmuxService(readDirectory: {
            signal.yield(())
            for await _ in released { break }
            return "/remote-current"
        })
        let manager = makeManager(
            network: PassthroughSubject<TerminalNetworkReadiness, Never>(),
            effects: TerminalEffectRecorder(), remoteSessions: remoteSessions,
            remoteMosh: RecordingTerminalRemoteMoshService(), deviceID: "directory-refresh"
        )
        let tab = TerminalTab(serverId: UUID(), title: "Directory")
        install(tab, in: manager)
        manager.sessionState.updatePane(tab.rootPaneId) { $0.workingDirectory = "/saved" }
        manager.remoteSessionCoordinator.setAttachment(
            for: tab.rootPaneId,
            identifier: try RemoteSessionIdentifier(backendIdentifier: .tmux, validating: "managed"),
            ownership: .managed
        )
        manager.remoteSessionCoordinator.directoryRefreshes[tab.rootPaneId] = .pending(
            client: .testing(), runtime: try directoryTestRuntime()
        )
        manager.remoteSessionCoordinator.startDirectoryRefresh(for: tab.rootPaneId)
        guard case .running(let task) = manager.remoteSessionCoordinator.directoryRefreshes[tab.rootPaneId] else {
            Issue.record("Directory refresh did not start")
            await manager.resetForTesting()
            return
        }
        for await _ in started { break }
        switch outcome {
        case .apply: break
        case .cancel: manager.remoteSessionCoordinator.clearRuntimeState(for: tab.rootPaneId)
        case .newerLocalDirectory:
            manager.sessionState.updatePane(tab.rootPaneId) { $0.workingDirectory = "/newer-local" }
        }
        release.yield(())
        await task.value
        let expected = switch outcome {
        case .apply: "/remote-current"
        case .cancel: "/saved"
        case .newerLocalDirectory: "/newer-local"
        }
        #expect(manager.sessionState.paneState(for: tab.rootPaneId)?.workingDirectory == expected)
        #expect(manager.remoteSessionCoordinator.directoryRefreshes.isEmpty)
        await manager.resetForTesting()
    }

    @Test
    func splitStillReadsItsSourceDirectoryBeforeLaunch() async throws {
        let remoteSessions = RecordingTerminalRemoteTmuxService(readDirectory: { "/source-current" })
        let manager = makeManager(
            network: PassthroughSubject<TerminalNetworkReadiness, Never>(),
            effects: TerminalEffectRecorder(), remoteSessions: remoteSessions,
            remoteMosh: RecordingTerminalRemoteMoshService(), deviceID: "split-directory"
        )
        let source = TerminalTab(serverId: UUID(), title: "Source")
        let split = TerminalTab(serverId: source.serverId, title: "Split")
        install(source, in: manager)
        install(split, in: manager)
        manager.sessionState.updatePane(split.rootPaneId) {
            $0.seedPaneId = source.rootPaneId
            $0.workingDirectory = "/saved"
        }
        manager.remoteSessionCoordinator.setAttachment(
            for: source.rootPaneId,
            identifier: try RemoteSessionIdentifier(backendIdentifier: .tmux, validating: "source"),
            ownership: .managed
        )
        let directory = await manager.remoteSessionCoordinator.resolveWorkingDirectory(
            for: split.rootPaneId, using: .testing(), runtime: try directoryTestRuntime()
        )
        #expect(directory == "/source-current")
        #expect(await remoteSessions.directoryRequestCount() == 1)
        await manager.resetForTesting()
    }

    private func directoryTestRuntime() throws -> RemoteSessionRuntime {
        RemoteSessionRuntime(probe: RemoteSessionProbe(
            backendIdentifier: .tmux,
            executable: try RemoteSessionExecutable(validating: "/usr/bin/tmux"),
            implementationVariant: "tmux-posix", rawVersion: "tmux 3.5",
            semanticVersion: .init(major: 3, minor: 5, patch: 0),
            shellFamily: .posix, shellExecutable: "sh"
        ))
    }

    @Test
    func openingTheFirstTabPreparesTheConnectionOnce() async throws {
        let effects = TerminalEffectRecorder()
        let manager = makeManager(
            network: PassthroughSubject<TerminalNetworkReadiness, Never>(),
            effects: effects,
            remoteSessions: RecordingTerminalRemoteTmuxService(),
            remoteMosh: RecordingTerminalRemoteMoshService(),
            deviceID: "initial-connection"
        )
        let server = makeServer()

        _ = try await manager.openTab(for: server)
        _ = try await manager.openTab(for: server)

        #expect(effects.initialConnectionPreparations == [server.id])
        await manager.resetForTesting()
    }

    @Test(arguments: [false, true], [false, true])
    func cleanupWaitsForAttachmentAndKeepsEveryServerProfile(cancelBeforeAttachment: Bool, failFirstAttempt: Bool) async throws {
        let remoteSessions = RecordingTerminalRemoteTmuxService(failNextCleanup: failFirstAttempt)
        let manager = makeManager(
            network: PassthroughSubject<TerminalNetworkReadiness, Never>(),
            effects: TerminalEffectRecorder(),
            remoteSessions: remoteSessions,
            remoteMosh: RecordingTerminalRemoteMoshService(),
            remoteSessionEnabled: true,
            startupBehavior: .createManaged,
            deviceID: "shared-host-device"
        )
        let firstTab = TerminalTab(serverId: UUID(), title: "First profile")
        let secondTab = TerminalTab(serverId: UUID(), title: "Second profile")
        install(firstTab, in: manager)
        install(secondTab, in: manager)
        let firstIdentifier = try RemoteSessionIdentifier(
            backendIdentifier: .tmux,
            validating: "first-profile-session"
        )
        let secondIdentifier = try RemoteSessionIdentifier(
            backendIdentifier: .tmux,
            validating: "second-profile-session"
        )
        manager.remoteSessionCoordinator.setAttachment(
            for: firstTab.rootPaneId,
            identifier: firstIdentifier,
            ownership: .managed
        )
        manager.remoteSessionCoordinator.setAttachment(
            for: secondTab.rootPaneId,
            identifier: secondIdentifier,
            ownership: .managed
        )

        let client = SSHClient.testing()
        let startToken = try #require(
            manager.transportCoordinator.beginShellStart(
                for: firstTab.rootPaneId,
                client: client
            )
        )
        let probe = RemoteSessionProbe(
            backendIdentifier: .tmux,
            executable: try RemoteSessionExecutable(validating: "/usr/bin/tmux"),
            implementationVariant: "tmux-posix",
            rawVersion: "tmux 3.5",
            semanticVersion: RemoteSessionSemanticVersion(major: 3, minor: 5, patch: 0),
            shellFamily: .posix,
            shellExecutable: "sh"
        )

        _ = try await manager.remoteSessionCoordinator.startupPlan(
            for: firstTab.rootPaneId,
            serverID: firstTab.serverId,
            client: client,
            startToken: startToken,
            availabilityResolver: { .available(probe) }
        )

        #expect(await remoteSessions.lastCleanupKeepSet() == nil)
        #expect(await remoteSessions.directoryRequestCount() == 0)
        if cancelBeforeAttachment {
            manager.remoteSessionCoordinator.clearRuntimeState(for: firstTab.rootPaneId)
        }
        manager.remoteSessionCoordinator.confirmManagedSession(for: firstTab.rootPaneId)
        if case .running(let task) = manager.remoteSessionCoordinator.directoryRefreshes[firstTab.rootPaneId] {
            await task.value
        }
        for state in manager.remoteSessionCoordinator.cleanupStates.values {
            if case .running(_, let task) = state { await task.value }
        }
        if failFirstAttempt && !cancelBeforeAttachment {
            #expect(manager.remoteSessionCoordinator.cleanupStates.isEmpty)
            #expect(await remoteSessions.lastCleanupKeepSet() == nil)
            _ = try await manager.remoteSessionCoordinator.startupPlan(
                for: firstTab.rootPaneId, serverID: firstTab.serverId,
                client: client, startToken: startToken,
                availabilityResolver: { .available(probe) }
            )
            manager.remoteSessionCoordinator.confirmManagedSession(for: firstTab.rootPaneId)
            if case .running(let task) = manager.remoteSessionCoordinator.directoryRefreshes[firstTab.rootPaneId] {
                await task.value
            }
            for state in manager.remoteSessionCoordinator.cleanupStates.values {
                if case .running(_, let task) = state { await task.value }
            }
            #expect(manager.remoteSessionCoordinator.cleanupStates.values.contains {
                if case .completed = $0 { return true }
                return false
            })
        }
        if cancelBeforeAttachment {
            #expect(await remoteSessions.lastCleanupKeepSet() == nil)
            #expect(await remoteSessions.directoryRequestCount() == 0)
        } else {
            #expect(await remoteSessions.lastCleanupKeepSet() == [firstIdentifier, secondIdentifier])
            #expect(await remoteSessions.directoryRequestCount() == (failFirstAttempt ? 2 : 1))
        }
        await manager.resetForTesting()
    }

    @Test
    func deniedTabDoesNotPromptForUnlockOrStartAConnection() async throws {
        let effects = TerminalEffectRecorder()
        effects.allowNewTab = false
        let manager = makeManager(
            network: PassthroughSubject<TerminalNetworkReadiness, Never>(),
            effects: effects,
            remoteSessions: RecordingTerminalRemoteTmuxService(),
            remoteMosh: RecordingTerminalRemoteMoshService(),
            deviceID: "tab-access"
        )
        let server = makeServer()
        await #expect(throws: SessionListActions.OpenError.tabLimit) {
            try await manager.openTab(for: server)
        }
        #expect(effects.authorizationRequests.isEmpty)
        #expect(effects.initialConnectionPreparations.isEmpty)
        #expect(manager.sessionState.tabs(for: server.id).isEmpty)
        await manager.resetForTesting()
    }

    @Test
    func accessIsCheckedAgainAfterUnlockBeforeAnyConnectionWork() async throws {
        let effects = TerminalEffectRecorder()
        let gate = TerminalAuthorizationGate()
        effects.authorizationGate = gate
        let manager = makeManager(
            network: PassthroughSubject<TerminalNetworkReadiness, Never>(),
            effects: effects,
            remoteSessions: RecordingTerminalRemoteTmuxService(),
            remoteMosh: RecordingTerminalRemoteMoshService(),
            deviceID: "access"
        )
        let server = makeServer()
        let pending = Task { try await manager.openTab(for: server) }
        #expect(await gate.waitUntilBlocked())
        effects.allowNewTab = false
        await gate.resolve(true)
        await #expect(throws: SessionListActions.OpenError.tabLimit) { try await pending.value }
        #expect(effects.initialConnectionPreparations.isEmpty)
        #expect(manager.sessionState.tabs(for: server.id).isEmpty)
        await manager.resetForTesting()
    }

    @Test
    func disconnectInvalidatesAuthorizedTabOpenBeforeItMutatesSessionState() async throws {
        let effects = TerminalEffectRecorder()
        let gate = TerminalAuthorizationGate()
        effects.authorizationGate = gate
        let manager = makeManager(
            network: PassthroughSubject<TerminalNetworkReadiness, Never>(),
            effects: effects,
            remoteSessions: RecordingTerminalRemoteTmuxService(),
            remoteMosh: RecordingTerminalRemoteMoshService(),
            deviceID: "tab-open-generation"
        )
        let server = makeServer()
        let staleOpen = Task {
            try await manager.openTab(for: server)
        }
        #expect(await gate.waitUntilBlocked())

        manager.disconnectServer(server.id)
        effects.authorizationGate = nil
        let replacement = try await manager.openTab(for: server)
        await gate.resolve(true)

        do {
            _ = try await staleOpen.value
            Issue.record("The stale authorized tab open should be cancelled")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Expected CancellationError, got \(error)")
        }
        #expect(manager.sessionState.tabs(for: server.id) == [replacement])
        await manager.resetForTesting()
    }
}
