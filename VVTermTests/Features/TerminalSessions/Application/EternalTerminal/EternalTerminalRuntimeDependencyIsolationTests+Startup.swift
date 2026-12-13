import ETSession
import Foundation
import Testing
@testable import VVTerm

extension EternalTerminalRuntimeDependencyIsolationTests {
    @Test
    func rejectedStartupSendClearsReplayGuardAndResumeContext() async throws {
        let plan = try managedStartupPlan()
        let session = TestEternalTerminalSession(
            sendFailure: .connectionClosed,
            startupPlan: plan
        )
        var replayGuardStates: [Bool] = []
        var resumeContexts: [RemoteSessionLifecycleContext?] = []
        let runtime = makeRuntime(
            dependencies: EternalTerminalRuntimeDependencies(
                remoteSessionKiller: EternalTerminalRemoteSessionKillRecorder(),
                sessionPreparer: SequencedEternalTerminalSessionPreparer(
                    sessions: [session]
                )
            ),
            setResumeContext: { _, context in
                resumeContexts.append(context)
            },
            setStartupActionReplayGuard: { _, isPending in
                replayGuardStates.append(isPending)
            }
        )

        runtime.resize(cols: 80, rows: 24, pixelSize: nil)
        runtime.startIfNeeded()
        #expect(await session.waitUntilSendIsAttempted())
        for _ in 0..<2_000 {
            if replayGuardStates == [true, false] { break }
            await Task.yield()
        }

        #expect(replayGuardStates == [true, false])
        #expect(resumeContexts.count == 2)
        if resumeContexts.count == 2 {
            #expect(resumeContexts[0] == plan.remoteSessionLifecycle)
            #expect(resumeContexts[1] == nil)
        }
        await runtime.close()
    }

    @Test
    func disconnectedReliableSendAcceptanceKeepsReplayGuard() async {
        let session = TestEternalTerminalSession(
            stateBeforeSendReturns: .disconnected,
            startupPlan: TerminalShellStartupPlan(
                command: "notify-deployment",
                remoteSessionLifecycle: nil,
                mayExecuteUserStartupAction: true
            )
        )
        var replayGuardStates: [Bool] = []
        let runtime = makeRuntime(
            dependencies: EternalTerminalRuntimeDependencies(
                remoteSessionKiller: EternalTerminalRemoteSessionKillRecorder(),
                sessionPreparer: SequencedEternalTerminalSessionPreparer(
                    sessions: [session]
                )
            ),
            setStartupActionReplayGuard: { _, isPending in
                replayGuardStates.append(isPending)
            }
        )

        runtime.resize(cols: 80, rows: 24, pixelSize: nil)
        runtime.startIfNeeded()
        #expect(await session.waitUntilCommandIsSent())

        #expect(replayGuardStates == [true])
        await runtime.close()
    }

    @Test
    func transportFailureAfterReliableAcceptanceKeepsReplayGuard() async {
        let session = TestEternalTerminalSession(
            startupPlan: TerminalShellStartupPlan(
                command: "notify-deployment",
                remoteSessionLifecycle: nil,
                mayExecuteUserStartupAction: true
            )
        )
        var replayGuardStates: [Bool] = []
        let runtime = makeRuntime(
            dependencies: EternalTerminalRuntimeDependencies(
                remoteSessionKiller: EternalTerminalRemoteSessionKillRecorder(),
                sessionPreparer: SequencedEternalTerminalSessionPreparer(
                    sessions: [session]
                )
            ),
            setStartupActionReplayGuard: { _, isPending in
                replayGuardStates.append(isPending)
            }
        )

        runtime.resize(cols: 80, rows: 24, pixelSize: nil)
        runtime.startIfNeeded()
        #expect(await session.waitUntilCommandIsSent())
        await session.emit(.failed(.transport))
        for _ in 0..<20 { await Task.yield() }

        #expect(replayGuardStates == [true])
        await runtime.close()
    }

    @Test
    func resumedSessionDoesNotSendStartupCommandAgain() async {
        let session = TestEternalTerminalSession(
            startupPlan: TerminalShellStartupPlan(
                command: "notify-deployment",
                remoteSessionLifecycle: nil,
                mayExecuteUserStartupAction: true
            )
        )
        let runtime = makeRuntime(
            dependencies: EternalTerminalRuntimeDependencies(
                remoteSessionKiller: EternalTerminalRemoteSessionKillRecorder(),
                sessionPreparer: SequencedEternalTerminalSessionPreparer(
                    sessions: [session],
                    origin: .resumed
                )
            ),
            resumedStandaloneAction: true
        )

        runtime.resize(cols: 80, rows: 24, pixelSize: nil)
        runtime.startIfNeeded()
        for _ in 0..<2_000 {
            if !runtime.isStartInFlight { break }
            await Task.yield()
        }

        #expect(await session.sendAttemptCount() == 0)
        await runtime.close()
    }

    @Test
    func staleRuntimeCannotClearCurrentReplayGuardAfterSendRejection() async {
        let ownerState = EternalTerminalOwnerState()
        let sendGate = EternalTerminalSendGate()
        let session = TestEternalTerminalSession(
            sendGate: sendGate,
            sendFailure: .connectionClosed,
            startupPlan: TerminalShellStartupPlan(
                command: "notify-deployment",
                remoteSessionLifecycle: nil,
                mayExecuteUserStartupAction: true
            )
        )
        var replayGuardStates: [Bool] = []
        let runtime = makeRuntime(
            dependencies: EternalTerminalRuntimeDependencies(
                remoteSessionKiller: EternalTerminalRemoteSessionKillRecorder(),
                sessionPreparer: SequencedEternalTerminalSessionPreparer(
                    sessions: [session]
                )
            ),
            ownerState: ownerState,
            setStartupActionReplayGuard: { _, isPending in
                replayGuardStates.append(isPending)
            }
        )

        runtime.resize(cols: 80, rows: 24, pixelSize: nil)
        runtime.startIfNeeded()
        #expect(await sendGate.waitUntilBlocked())
        #expect(replayGuardStates == [true])
        ownerState.isCurrent = false
        await sendGate.release()
        for _ in 0..<20 { await Task.yield() }

        #expect(replayGuardStates == [true])
        await runtime.close()
    }

    @Test
    func resumedStandaloneActionKeepsItsOneTimeCompletionState() async {
        let session = TestEternalTerminalSession()
        var endReasons: [TerminalShellEndReason] = []
        let dependencies = EternalTerminalRuntimeDependencies(
            remoteSessionKiller: EternalTerminalRemoteSessionKillRecorder(),
            sessionPreparer: SequencedEternalTerminalSessionPreparer(
                sessions: [session],
                origin: .resumed
            )
        )
        let runtime = makeRuntime(
            dependencies: dependencies,
            resumedStandaloneAction: true,
            handleShellEnd: { _, _, reason in
                endReasons.append(reason)
            }
        )

        runtime.resize(cols: 80, rows: 24, pixelSize: nil)
        runtime.startIfNeeded()
        for _ in 0..<2_000 {
            if !runtime.isStartInFlight { break }
            await Task.yield()
        }
        await session.finish()
        for _ in 0..<2_000 {
            if !endReasons.isEmpty { break }
            await Task.yield()
        }

        #expect(endReasons == [.standaloneStartupActionCompleted])
        await runtime.close()
    }

    @Test
    func cancelledConnectCannotClearReplacementOrCloseAnAcceptedSessionTwice() async {
        let gate = EternalTerminalConnectGate()
        let firstSession = TestEternalTerminalSession(connectGate: gate)
        let replacementSession = TestEternalTerminalSession(connectGate: gate)
        let dependencies = EternalTerminalRuntimeDependencies(
            remoteSessionKiller: EternalTerminalRemoteSessionKillRecorder(),
            sessionPreparer: SequencedEternalTerminalSessionPreparer(
                sessions: [firstSession, replacementSession]
            )
        )
        let runtime = makeRuntime(dependencies: dependencies)

        runtime.startIfNeeded()
        #expect(await gate.waitForCount(1))
        runtime.abortConnection()
        runtime.startIfNeeded()
        #expect(await gate.waitForCount(2))

        await gate.release(at: 0)
        for _ in 0..<20 { await Task.yield() }

        #expect(runtime.isStartInFlight)
        #expect(await firstSession.closeCount() == 1)

        await runtime.close()
        await gate.release(at: 1)
        for _ in 0..<20 { await Task.yield() }

        #expect(await firstSession.closeCount() == 1)
        #expect(await replacementSession.closeCount() == 1)
    }

    @Test
    func remoteSessionKillsUseTheirInjectedOwner() async {
        let firstSessions = EternalTerminalRemoteSessionKillRecorder()
        let secondSessions = EternalTerminalRemoteSessionKillRecorder()
        let firstDependencies = dependencies(sessions: firstSessions)
        let secondDependencies = dependencies(sessions: secondSessions)
        let identifier = try! RemoteSessionIdentifier(
            backendIdentifier: .tmux,
            validating: "first-session"
        )
        await firstDependencies.killRemoteSession(
            identifier,
            using: SSHClient.testing()
        )

        #expect(await firstSessions.recordedIdentifiers() == [identifier])
        #expect(await secondSessions.recordedIdentifiers().isEmpty)

        await secondDependencies.killRemoteSession(identifier, using: SSHClient.testing())
        #expect(await firstSessions.recordedIdentifiers() == [identifier])
        #expect(await secondSessions.recordedIdentifiers() == [identifier])
    }

    func dependencies(
        sessions: EternalTerminalRemoteSessionKillRecorder
    ) -> EternalTerminalRuntimeDependencies {
        EternalTerminalRuntimeDependencies(
            remoteSessionKiller: sessions,
            sessionPreparer: FailingEternalTerminalSessionPreparer()
        )
    }

    func makeRuntime(
        dependencies: EternalTerminalRuntimeDependencies,
        resumedStandaloneAction: Bool = false,
        ownerState: EternalTerminalOwnerState? = nil,
        resumeContext: RemoteSessionLifecycleContext? = nil,
        setResumeContext: @MainActor @Sendable @escaping (
            UUID,
            RemoteSessionLifecycleContext?
        ) -> Void = { _, _ in },
        setStartupActionReplayGuard: @MainActor @Sendable @escaping (
            UUID,
            Bool
        ) -> Void = { _, _ in },
        handleShellEnd: @MainActor @Sendable @escaping (
            UUID,
            UUID,
            TerminalShellEndReason
        ) -> Void = { _, _, _ in }
    ) -> EternalTerminalRuntime {
        let server = Server(
            workspaceId: UUID(),
            name: "Isolated ET",
            host: "example.invalid",
            username: "test"
        )
        return EternalTerminalRuntime(
            paneId: UUID(),
            server: server,
            credentials: ServerCredentials(serverId: server.id),
            ownerAccess: EternalTerminalRuntimeOwnerAccess(
                isCurrent: { _, _ in ownerState?.isCurrent ?? true },
                startupPlan: { _, _, _, _ in throw CancellationError() },
                resumeContext: { _ in resumeContext },
                setResumeContext: setResumeContext,
                startupActionReplayPending: { _ in
                    resumedStandaloneAction
                },
                setStartupActionReplayPending: setStartupActionReplayGuard,
                remoteSessionAttached: { _ in },
                updateConnectionState: { _, _ in },
                markEternalTerminalTransport: { _ in },
                handleShellEnd: handleShellEnd,
                unregister: { _, _ in }
            ),
            dependencies: dependencies
        )
    }

    private func managedStartupPlan() throws -> TerminalShellStartupPlan {
        let lifecycle = try RemoteSessionLifecycleContext(
            attachment: RemoteSessionAttachment(
                identifier: RemoteSessionIdentifier(
                    backendIdentifier: .tmux,
                    validating: "vvterm-managed"
                ),
                ownership: .managed
            ),
            legacyTmuxMarkerToken: "marker-token"
        )
        return TerminalShellStartupPlan(
            command: "create-managed-session",
            remoteSessionLifecycle: lifecycle,
            mayExecuteUserStartupAction: true
        )
    }
}
