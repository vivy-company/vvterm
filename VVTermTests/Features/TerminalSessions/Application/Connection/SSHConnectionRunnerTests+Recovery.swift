import Foundation
import os.log
import Testing
@testable import VVTerm

extension SSHConnectionRunnerTests {
    @Test
    func restoredMoshActionKeepsItsOneTimeCompletionState() async {
        let fixture = makeFixture()
        await fixture.channel.finish()
        var freshStartupRequested = false
        var registeredPlan: TerminalShellStartupPlan?
        var endReason: TerminalShellEndReason?
        let transport = SSHConnectionRunnerTransport(
            connect: { _, _ in },
            startShell: { _, _, _, _, _, _ in
                Issue.record("A restored Mosh shell must not start a fresh shell")
                return fixture.shell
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
            onAttempt: { _ in },
            startupPlan: {
                freshStartupRequested = true
                return .plainShell
            },
            restoreMoshShell: { _, _ in
                SSHConnectionRestoredShell(
                    shell: fixture.shell,
                    remoteSessionLifecycle: nil,
                    startupActionReplayPending: true
                )
            },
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

        #expect(!freshStartupRequested)
        #expect(registeredPlan?.mayExecuteStandaloneUserStartupAction == true)
        #expect(endReason == .standaloneStartupActionCompleted)
    }

    @Test
    func cancellationAfterShellOpenClosesUnregisteredShellExactlyOnce() async {
        let fixture = makeFixture()
        let gate = SSHConnectionRunnerTestGate()
        let recorder = SSHConnectionRunnerTestRecorder()
        let transport = makeTransport(
            shell: fixture.shell,
            recorder: recorder,
            startShell: { columns, rows in
                await recorder.recordStart(columns: columns, rows: rows)
                await gate.suspend()
            }
        )

        let task = Task {
            await run(
                fixture: fixture,
                transport: transport,
                registerShell: { _, _ in
                    await recorder.recordRegistration()
                    return true
                }
            )
        }

        #expect(await gate.waitUntilSuspended())
        task.cancel()
        await gate.resume()
        await task.value

        #expect(await recorder.recordedStartSizes() == [[132, 43]])
        #expect(await recorder.closeCount(for: fixture.shell.id) == 1)
        #expect(await recorder.registrations() == 0)
    }

    @Test
    func rejectedRegistrationLeavesShellCleanupToManagerOwner() async {
        let fixture = makeFixture()
        let recorder = SSHConnectionRunnerTestRecorder()
        let transport = makeTransport(
            shell: fixture.shell,
            recorder: recorder,
            startShell: { columns, rows in
                await recorder.recordStart(columns: columns, rows: rows)
            }
        )

        await run(
            fixture: fixture,
            transport: transport,
            registerShell: { _, _ in
                await recorder.recordRegistration()
                return false
            }
        )

        #expect(await recorder.recordedStartSizes() == [[132, 43]])
        #expect(await recorder.registrations() == 1)
        #expect(await recorder.closeCount(for: fixture.shell.id) == 0)
    }

    struct Fixture {
        let server: Server
        let credentials: ServerCredentials
        let channel: TerminalOutputChannel
        let shell: ShellHandle
    }

    @Test
    func startShellUsesSettledLiveTerminalSizeInsteadOfStaleInitialState() async {
        let fixture = makeFixture()
        let recorder = SSHConnectionRunnerTestRecorder()
        let liveState = await MainActor.run {
            SSHConnectionRunnerTerminalStateBox(
                SSHConnectionInitialTerminalState(columns: 80, rows: 24, pixelSize: nil)
            )
        }

        let transport = SSHConnectionRunnerTransport(
            connect: { _, _ in
                await MainActor.run {
                    liveState.value = SSHConnectionInitialTerminalState(
                        columns: 168,
                        rows: 52,
                        pixelSize: TerminalPixelSize(width: 1680, height: 1040)
                    )
                }
            },
            startShell: { columns, rows, _, _, _, _ in
                await recorder.recordStart(columns: columns, rows: rows)
                await fixture.channel.finish()
                return fixture.shell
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
            currentTerminalState: { liveState.value },
            logger: Logger(subsystem: "SSHConnectionRunnerTests", category: "Runner"),
            shouldContinueConnection: { true },
            onAttempt: { _ in },
            startupPlan: { .plainShell },
            restoreMoshShell: { _, _ in nil },
            registerShell: { _, _ in true },
            onTitleChange: { _ in },
            writeOutput: { _ in true },
            shouldResetClient: { _ in false },
            onProcessExit: { _, _ in },
            onFailure: { error in
                Issue.record("Unexpected runner failure: \(error.localizedDescription)")
            }
        )

        #expect(await recorder.recordedStartSizes() == [[168, 52]])
    }

    func makeFixture() -> Fixture {
        let server = Server(
            workspaceId: UUID(),
            name: "Runner",
            host: "runner.example.invalid",
            username: "tester"
        )
        var credentials = ServerCredentials(serverId: server.id)
        credentials.credentialBinding = ServerCredentialBinding(server: server)
        let channel = TerminalOutputChannel()
        let shell = ShellHandle(
            id: UUID(),
            stream: TerminalOutputStream(channel: channel)
        )
        return Fixture(
            server: server,
            credentials: credentials,
            channel: channel,
            shell: shell
        )
    }

    func makeTransport(
        shell: ShellHandle,
        recorder: SSHConnectionRunnerTestRecorder,
        startShell: @escaping @Sendable (_ columns: Int, _ rows: Int) async -> Void
    ) -> SSHConnectionRunnerTransport {
        SSHConnectionRunnerTransport(
            connect: { _, _ in },
            startShell: { columns, rows, _, _, _, _ in
                await startShell(columns, rows)
                return shell
            },
            disconnect: {},
            closeShell: { shellId in
                await recorder.recordClose(shellId: shellId)
            },
            execute: { _, _ in "" }
        )
    }

    func run(
        fixture: Fixture,
        transport: SSHConnectionRunnerTransport,
        startupPlan: @MainActor @escaping @Sendable () async throws
            -> TerminalShellStartupPlan = { .plainShell },
        setStartupActionReplayGuard: @MainActor @escaping @Sendable (
            Bool
        ) -> Void = { _ in },
        onRemoteSessionAttached: @MainActor @escaping @Sendable () -> Void = {},
        registerShell: @MainActor @escaping @Sendable (
            ShellHandle,
            TerminalShellStartupPlan
        ) async -> Bool
    ) async {
        await SSHConnectionRunner.run(
            server: fixture.server,
            credentials: fixture.credentials,
            transport: transport,
            initialTerminalState: SSHConnectionInitialTerminalState(
                columns: 132,
                rows: 43,
                pixelSize: nil
            ),
            logger: Logger(subsystem: "SSHConnectionRunnerTests", category: "Runner"),
            shouldContinueConnection: { true },
            onAttempt: { _ in },
            startupPlan: startupPlan,
            setStartupActionReplayGuard: setStartupActionReplayGuard,
            onRemoteSessionAttached: onRemoteSessionAttached,
            restoreMoshShell: { _, _ in nil },
            registerShell: registerShell,
            onTitleChange: { _ in },
            writeOutput: { _ in true },
            shouldResetClient: { _ in false },
            onProcessExit: { _, _ in },
            onFailure: { error in
                Issue.record("Unexpected runner failure: \(error.localizedDescription)")
            }
        )
    }
}
