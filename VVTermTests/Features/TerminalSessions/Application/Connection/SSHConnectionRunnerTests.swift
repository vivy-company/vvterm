import Foundation
import os.log
import Testing
@testable import VVTerm

actor SSHConnectionRunnerTestGate {
    private var continuation: CheckedContinuation<Void, Never>?

    func suspend() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilSuspended() async -> Bool {
        for _ in 0..<100_000 {
            if continuation != nil { return true }
            await Task.yield()
        }
        return continuation != nil
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

actor SSHConnectionRunnerTestRecorder {
    private var closeShellIds: [UUID] = []
    private var registrationCount = 0
    private var startSizes: [(columns: Int, rows: Int)] = []

    func recordClose(shellId: UUID) {
        closeShellIds.append(shellId)
    }

    func recordRegistration() {
        registrationCount += 1
    }

    func recordStart(columns: Int, rows: Int) {
        startSizes.append((columns, rows))
    }

    func closeCount(for shellId: UUID) -> Int {
        closeShellIds.reduce(into: 0) { count, closedShellId in
            if closedShellId == shellId {
                count += 1
            }
        }
    }

    func registrations() -> Int {
        registrationCount
    }

    func recordedStartSizes() -> [[Int]] {
        startSizes.map { [$0.columns, $0.rows] }
    }
}

@MainActor
final class SSHConnectionRunnerTerminalStateBox {
    var value: SSHConnectionInitialTerminalState

    init(_ value: SSHConnectionInitialTerminalState) {
        self.value = value
    }
}

@MainActor
final class SSHConnectionRunnerPendingStateRecorder {
    private(set) var states: [Bool] = []

    func record(_ isPending: Bool) {
        states.append(isPending)
    }
}

enum SSHConnectionRunnerPreDispatchFailure: CaseIterable, Sendable {
    case channelOpen
    case disconnected
    case ptyRequest
    case processRequestDenied

    var error: SSHError {
        switch self {
        case .channelOpen: .channelOpenFailed
        case .disconnected: .disconnectedBeforeShellRequest
        case .ptyRequest: .ptyRequestFailed
        case .processRequestDenied: .processRequestDenied
        }
    }
}

@Suite(.serialized)
@MainActor
struct SSHConnectionRunnerTests {
    @Test
    func scriptPreparationFailureAllowsManualRetryWithoutReplayingAnAction() async {
        let fixture = makeFixture()
        let pending = SSHConnectionRunnerPendingStateRecorder()
        var attempts: [Int] = []
        var reportedPreparationFailure = false
        let transport = SSHConnectionRunnerTransport(
            connect: { _, _ in },
            startShell: { _, _, _, _, _, profile in
                #expect(profile?.family == .powershell)
                throw SSHShellPreparationError(underlying: SFTPTransportError.invalidEntryName)
            },
            disconnect: {}, closeShell: { _ in }, execute: { _, _ in "" }
        )
        await SSHConnectionRunner.run(
            server: fixture.server, credentials: fixture.credentials, transport: transport,
            initialTerminalState: .init(columns: 80, rows: 24, pixelSize: nil),
            logger: Logger(subsystem: "SSHConnectionRunnerTests", category: "Runner"),
            shouldContinueConnection: { true }, onAttempt: { attempts.append($0) },
            startupPlan: {
                TerminalShellStartupPlan(
                    command: "notify-deployment", remoteSessionLifecycle: nil,
                    mayExecuteUserStartupAction: true,
                    shellProfile: .powershell(executableName: "powershell.exe")
                )
            },
            setStartupActionReplayGuard: pending.record,
            restoreMoshShell: { _, _ in nil }, registerShell: { _, _ in true },
            onTitleChange: { _ in }, writeOutput: { _ in true }, shouldResetClient: { _ in false },
            onProcessExit: { _, _ in },
            onFailure: { reportedPreparationFailure = $0 is SSHShellPreparationError }
        )
        #expect(attempts == [1])
        #expect(pending.states == [true, false])
        #expect(reportedPreparationFailure)
        #expect(!TerminalConnectionFailure.transport(
            SSHShellPreparationError(underlying: SFTPTransportError.invalidEntryName)
        ).allowsAutomaticReconnectRetry)
        #expect(!TerminalConnectionFailure.transport(
            SSHCommandExitError(exitStatus: 1)
        ).allowsAutomaticReconnectRetry)
    }

    @Test
    func plainStartupActionFailureStopsConnectionAttempts() async {
        let fixture = makeFixture()
        let recorder = SSHConnectionRunnerTestRecorder()
        let startupCommand = "notify-deployment"
        var attempts: [Int] = []
        var reportedFailure: SSHError?
        let pendingStateRecorder = SSHConnectionRunnerPendingStateRecorder()
        let transport = SSHConnectionRunnerTransport(
            connect: { _, _ in },
            startShell: { columns, rows, _, command, mayExecuteUserStartupAction, _ in
                #expect(command == startupCommand)
                #expect(mayExecuteUserStartupAction)
                await recorder.recordStart(columns: columns, rows: rows)
                throw SSHError.notConnected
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
                columns: 132,
                rows: 43,
                pixelSize: nil
            ),
            logger: Logger(subsystem: "SSHConnectionRunnerTests", category: "Runner"),
            shouldContinueConnection: { true },
            onAttempt: { attempts.append($0) },
            startupPlan: {
                TerminalShellStartupPlan(
                    command: startupCommand,
                    remoteSessionLifecycle: nil,
                    mayExecuteUserStartupAction: true
                )
            },
            setStartupActionReplayGuard: pendingStateRecorder.record,
            restoreMoshShell: { _, _ in nil },
            registerShell: { _, _ in true },
            onTitleChange: { _ in },
            writeOutput: { _ in true },
            shouldResetClient: { _ in false },
            onProcessExit: { _, _ in },
            onFailure: { error in
                reportedFailure = error as? SSHError
            }
        )

        #expect(attempts == [1])
        #expect(await recorder.recordedStartSizes() == [[132, 43]])
        #expect(pendingStateRecorder.states == [true])
        guard case .startupCommandMayHaveRun = reportedFailure else {
            Issue.record("Expected the possible command execution failure")
            return
        }
    }

    @Test(arguments: SSHConnectionRunnerPreDispatchFailure.allCases)
    func preDispatchFailureClearsReplayGuardAndRetriesOnlyTransientErrors(
        _ failure: SSHConnectionRunnerPreDispatchFailure
    ) async {
        let fixture = makeFixture()
        let recorder = SSHConnectionRunnerTestRecorder()
        let pendingStateRecorder = SSHConnectionRunnerPendingStateRecorder()
        var attempts: [Int] = []
        var reportedFailure: SSHError?
        let transport = SSHConnectionRunnerTransport(
            connect: { _, _ in },
            startShell: { columns, rows, _, _, mayExecuteUserStartupAction, _ in
                #expect(mayExecuteUserStartupAction)
                await recorder.recordStart(columns: columns, rows: rows)
                throw failure.error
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
                columns: 132,
                rows: 43,
                pixelSize: nil
            ),
            logger: Logger(subsystem: "SSHConnectionRunnerTests", category: "Runner"),
            shouldContinueConnection: { true },
            onAttempt: { attempts.append($0) },
            startupPlan: {
                TerminalShellStartupPlan(
                    command: "notify-deployment",
                    remoteSessionLifecycle: nil,
                    mayExecuteUserStartupAction: true
                )
            },
            setStartupActionReplayGuard: pendingStateRecorder.record,
            restoreMoshShell: { _, _ in nil },
            registerShell: { _, _ in true },
            onTitleChange: { _ in },
            writeOutput: { _ in true },
            shouldResetClient: { _ in false },
            onProcessExit: { _, _ in },
            onFailure: { error in reportedFailure = error as? SSHError }
        )

        let attemptCount = failure == .processRequestDenied ? 1 : 3
        #expect(attempts == Array(1...attemptCount))
        #expect(await recorder.recordedStartSizes() == Array(repeating: [132, 43], count: attemptCount))
        #expect(pendingStateRecorder.states == (0..<attemptCount).flatMap { _ in [true, false] })
        switch failure {
        case .channelOpen:
            guard case .channelOpenFailed = reportedFailure else {
                Issue.record("Expected the pre-dispatch channel-open failure")
                return
            }
        case .disconnected:
            guard case .disconnectedBeforeShellRequest = reportedFailure else {
                Issue.record("Expected the pre-dispatch disconnect")
                return
            }
        case .ptyRequest:
            guard case .ptyRequestFailed = reportedFailure else {
                Issue.record("Expected the pre-dispatch PTY failure")
                return
            }
        case .processRequestDenied:
            guard case .processRequestDenied = reportedFailure else {
                Issue.record("Expected the explicit process-request denial")
                return
            }
        }
    }

    @Test(arguments: [false, true])
    func broadShellRequestFailureDoesNotClearOrReplayStartupAction(
        _ usesPersistentSession: Bool
    ) async throws {
        let fixture = makeFixture()
        let pendingStateRecorder = SSHConnectionRunnerPendingStateRecorder()
        var attempts: [Int] = []
        var reportedFailure: SSHError?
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
                throw SSHError.shellRequestFailed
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
                    command: "notify-deployment",
                    remoteSessionLifecycle: lifecycle,
                    mayExecuteUserStartupAction: true
                )
            },
            setStartupActionReplayGuard: pendingStateRecorder.record,
            restoreMoshShell: { _, _ in nil },
            registerShell: { _, _ in true },
            onTitleChange: { _ in },
            writeOutput: { _ in true },
            shouldResetClient: { _ in false },
            onProcessExit: { _, _ in },
            onFailure: { error in reportedFailure = error as? SSHError }
        )

        #expect(attempts == [1])
        #expect(pendingStateRecorder.states == [true])
        guard case .startupCommandMayHaveRun = reportedFailure else {
            Issue.record("Expected the ambiguous startup-command failure")
            return
        }
    }
}
