import Foundation
import os.log
import Testing
@testable import VVTerm

extension SSHConnectionRunnerTests {
    @Test
    func unsupportedShellStartupActionPreservesTheActionableError() async {
        let fixture = makeFixture()
        var attempts: [Int] = []
        var reportedFailure: SSHError?
        let transport = SSHConnectionRunnerTransport(
            connect: { _, _ in },
            startShell: { _, _, _, _, _, _ in
                throw SSHError.unsupportedRemoteShellForStartupCommand
            },
            disconnect: {},
            closeShell: { _ in },
            execute: { _, _ in "" }
        )

        await SSHConnectionRunner.run(
            server: fixture.server,
            credentials: fixture.credentials,
            transport: transport,
            initialTerminalState: SSHConnectionInitialTerminalState(
                columns: 80,
                rows: 24,
                pixelSize: nil
            ),
            logger: Logger(subsystem: "SSHConnectionRunnerTests", category: "Runner"),
            shouldContinueConnection: { true },
            onAttempt: { attempts.append($0) },
            startupPlan: {
                TerminalShellStartupPlan(
                    command: "echo ready",
                    remoteSessionLifecycle: nil,
                    mayExecuteUserStartupAction: true
                )
            },
            restoreMoshShell: { _, _ in nil },
            registerShell: { _, _ in true },
            onTitleChange: { _ in },
            writeOutput: { _ in true },
            shouldResetClient: { _ in false },
            onProcessExit: { _, _ in },
            onFailure: { error in reportedFailure = error as? SSHError }
        )

        #expect(attempts == [1])
        guard case .unsupportedRemoteShellForStartupCommand = reportedFailure else {
            Issue.record("Expected the unsupported-shell startup error")
            return
        }
    }

    @Test(arguments: [false, true])
    func cancellationBeforeProcessRequestClearsReplayGuard(
        _ usesPersistentSession: Bool
    ) async throws {
        let fixture = makeFixture()
        let gate = SSHConnectionRunnerTestGate()
        let recorder = SSHConnectionRunnerTestRecorder()
        let pendingStateRecorder = SSHConnectionRunnerPendingStateRecorder()
        let startupCommand = "notify-deployment"
        let lifecycle: RemoteSessionLifecycleContext? = if usesPersistentSession {
            try RemoteSessionLifecycleContext(
                attachment: RemoteSessionAttachment(
                    identifier: RemoteSessionIdentifier(
                        backendIdentifier: .tmux,
                        validating: "vvterm-managed"
                    ),
                    ownership: .managed
                ),
                legacyTmuxMarkerToken: "marker-token"
            )
        } else {
            nil
        }
        let transport = SSHConnectionRunnerTransport(
            connect: { _, _ in },
            startShell: { columns, rows, _, command, _, _ in
                #expect(command == startupCommand)
                await recorder.recordStart(columns: columns, rows: rows)
                await gate.suspend()
                try Task.checkCancellation()
                return fixture.shell
            },
            disconnect: {},
            closeShell: { _ in },
            execute: { _, _ in "" }
        )

        let task = Task {
            await run(
                fixture: fixture,
                transport: transport,
                startupPlan: {
                    TerminalShellStartupPlan(
                        command: startupCommand,
                        remoteSessionLifecycle: lifecycle,
                        mayExecuteUserStartupAction: true
                    )
                },
                setStartupActionReplayGuard: { isPending in
                    pendingStateRecorder.record(isPending)
                },
                registerShell: { _, _ in true }
            )
        }

        #expect(await gate.waitUntilSuspended())
        task.cancel()
        await gate.resume()
        await task.value

        #expect(await recorder.recordedStartSizes() == [[132, 43]])
        #expect(pendingStateRecorder.states == [true, false])
    }

    @Test(arguments: [false, true])
    func cancellationAfterProcessRequestStartsKeepsReplayGuard(
        _ usesPersistentSession: Bool
    ) async throws {
        let fixture = makeFixture()
        let gate = SSHConnectionRunnerTestGate()
        let pendingStateRecorder = SSHConnectionRunnerPendingStateRecorder()
        let lifecycle: RemoteSessionLifecycleContext? = if usesPersistentSession {
            try RemoteSessionLifecycleContext(
                attachment: RemoteSessionAttachment(
                    identifier: RemoteSessionIdentifier(
                        backendIdentifier: .tmux,
                        validating: "vvterm-managed"
                    ),
                    ownership: .managed
                ),
                legacyTmuxMarkerToken: "marker-token"
            )
        } else {
            nil
        }
        let transport = SSHConnectionRunnerTransport(
            connect: { _, _ in },
            startShell: { _, _, _, _, _, _ in
                await gate.suspend()
                throw SSHError.processRequestOutcomeUnknown
            },
            disconnect: {},
            closeShell: { _ in },
            execute: { _, _ in "" }
        )

        let task = Task {
            await run(
                fixture: fixture,
                transport: transport,
                startupPlan: {
                    TerminalShellStartupPlan(
                        command: "notify-deployment",
                        remoteSessionLifecycle: lifecycle,
                        mayExecuteUserStartupAction: true
                    )
                },
                setStartupActionReplayGuard: pendingStateRecorder.record,
                registerShell: { _, _ in true }
            )
        }

        #expect(await gate.waitUntilSuspended())
        task.cancel()
        await gate.resume()
        await task.value

        #expect(pendingStateRecorder.states == [true])
    }

    @Test
    func managedActionReplayGuardClearsAfterAttachment() async throws {
        let fixture = makeFixture()
        let recorder = SSHConnectionRunnerTestRecorder()
        let pendingStateRecorder = SSHConnectionRunnerPendingStateRecorder()
        let envelope = RemoteSessionLifecycleEnvelope.make()
        let lifecycle = RemoteSessionLifecycleContext(
            attachment: RemoteSessionAttachment(
                identifier: try RemoteSessionIdentifier(
                    backendIdentifier: .tmux,
                    validating: "vvterm-managed"
                ),
                ownership: .managed
            ),
            envelope: envelope,
            presenceProbe: RemoteSessionPresenceProbe(
                command: "true",
                existsMarker: "exists",
                missingMarker: "missing"
            )
        )
        #expect(await fixture.channel.send(Data(
            RemoteSessionLifecycleMarker.sequence(envelope: envelope, event: .attached).utf8
        )))
        await fixture.channel.finish()

        await run(
            fixture: fixture,
            transport: makeTransport(
                shell: fixture.shell,
                recorder: recorder,
                startShell: { _, _ in }
            ),
            startupPlan: {
                TerminalShellStartupPlan(
                    command: "create-managed-session",
                    remoteSessionLifecycle: lifecycle,
                    mayExecuteUserStartupAction: true
                )
            },
            setStartupActionReplayGuard: pendingStateRecorder.record,
            onRemoteSessionAttached: {
                pendingStateRecorder.record(false)
            },
            registerShell: { _, _ in true }
        )

        #expect(pendingStateRecorder.states == [true, false])
    }

    @Test
    func completedStandaloneActionDoesNotRestoreDirectoryOrReconnect() async {
        let fixture = makeFixture()
        await fixture.channel.finish()
        var registeredPlan: TerminalShellStartupPlan?
        var endReason: TerminalShellEndReason?
        let transport = SSHConnectionRunnerTransport(
            connect: { _, _ in },
            startShell: { _, _, _, _, _, _ in fixture.shell },
            disconnect: {},
            closeShell: { _ in },
            execute: { _, _ in "" }
        )

        await SSHConnectionRunner.run(
            server: fixture.server,
            credentials: fixture.credentials,
            transport: transport,
            initialTerminalState: SSHConnectionInitialTerminalState(
                columns: 80,
                rows: 24,
                pixelSize: nil
            ),
            logger: Logger(subsystem: "SSHConnectionRunnerTests", category: "Runner"),
            shouldContinueConnection: { true },
            onAttempt: { _ in },
            startupPlan: {
                TerminalShellStartupPlan(
                    command: "exec vim",
                    remoteSessionLifecycle: nil,
                    mayExecuteUserStartupAction: true
                )
            },
            restoreMoshShell: { _, _ in nil },
            registerShell: { _, startupPlan in
                registeredPlan = startupPlan
                return true
            },
            onTitleChange: { _ in },
            writeOutput: { _ in true },
            shouldResetClient: { _ in false },
            onProcessExit: { _, reason in endReason = reason },
            onFailure: { error in
                Issue.record("Unexpected runner failure: \(error.localizedDescription)")
            }
        )

        #expect(registeredPlan?.mayExecuteStandaloneUserStartupAction == true)
        #expect(registeredPlan?.allowsPostLaunchWorkingDirectoryRestore == false)
        #expect(endReason == .standaloneStartupActionCompleted)
    }
}
