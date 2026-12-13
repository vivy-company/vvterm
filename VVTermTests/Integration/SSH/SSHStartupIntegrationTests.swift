import Foundation
import Testing
@testable import VVTerm

@Suite(.serialized)
struct SSHStartupIntegrationTests {
    final class ShellStartupBarrier: @unchecked Sendable {
        private let targetStage: SSHSession.ShellStartupStage
        private let entered = DispatchSemaphore(value: 0)
        private let release = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var observedSessionIsBlocking: Bool?

        init(stage: SSHSession.ShellStartupStage) {
            targetStage = stage
        }

        func handle(_ event: SSHSession.ShellStartupTestEvent) {
            guard event.stage == targetStage else { return }
            let shouldWait = lock.withLock { () -> Bool in
                guard observedSessionIsBlocking == nil else { return false }
                observedSessionIsBlocking = event.sessionIsBlocking
                return true
            }
            guard shouldWait else { return }
            entered.signal()
            _ = release.wait(timeout: .now() + 10)
        }

        func waitUntilEntered() -> Bool {
            entered.wait(timeout: .now() + 10) == .success
        }

        func resume() {
            release.signal()
        }

        var sessionWasBlocking: Bool? {
            lock.withLock { observedSessionIsBlocking }
        }
    }

    struct Configuration {
        let host: String
        let port: Int
        let username: String
        let privateKey: Data

        static func fromEnvironment() throws -> Configuration? {
            let environment = ProcessInfo.processInfo.environment
            guard environment["VVTERM_SSH_INTEGRATION"] == "1" else { return nil }
            guard let encodedKey = environment["VVTERM_SSH_PRIVATE_KEY_BASE64"] else {
                throw IntegrationError.missingEnvironment("VVTERM_SSH_PRIVATE_KEY_BASE64")
            }
            guard let privateKey = Data(base64Encoded: encodedKey) else {
                throw IntegrationError.invalidPrivateKey
            }
            guard let port = Int(environment["VVTERM_SSH_PORT"] ?? "22"),
                  (1...65_535).contains(port) else {
                throw IntegrationError.invalidPort
            }
            return Configuration(
                host: environment["VVTERM_SSH_HOST"] ?? "127.0.0.1",
                port: port,
                username: environment["VVTERM_SSH_USERNAME"] ?? "vvterm",
                privateKey: privateKey
            )
        }

        func withPort(_ port: Int) -> Configuration {
            Configuration(host: host, port: port, username: username, privateKey: privateKey)
        }
    }

    struct StartupResult {
        let transport: ShellTransport
        let fallbackReason: MoshFallbackReason?
        let elapsedMilliseconds: Int
    }

    enum IntegrationError: Error {
        case invalidPort
        case invalidPrivateKey
        case missingEnvironment(String)
        case noTerminalData
    }

    func makeIntegrationSSHClient() -> SSHClient {
        SSHClient.testing(
            hostKeyVerifier: KnownHostsManager.shared,
            moshBootstrap: RemoteMoshManager.shared
        )
    }

    @Test
    func sshAndMoshReachFirstTerminalByte() async throws {
        guard let configuration = try Configuration.fromEnvironment() else { return }

        let ssh = try await measureStartups(
            count: 6,
            configuration: configuration,
            mode: .standard
        )
        reportBenchmark(name: "ssh", results: ssh)
        #expect(ssh.allSatisfy { $0.transport == .ssh })

        let mosh = try await measureStartups(
            count: 6,
            configuration: configuration,
            mode: .mosh
        )
        reportBenchmark(name: "mosh", results: mosh)
        #expect(mosh.allSatisfy { $0.transport == .mosh })
    }

    @Test
    func missingMoshServerFallsBackWithExactReason() async throws {
        guard let configuration = try Configuration.fromEnvironment(),
              let port = integrationPort(named: "VVTERM_SSH_MISSING_MOSH_PORT") else { return }

        let result = try await measureStartup(
            configuration: configuration.withPort(port),
            mode: .mosh
        )
        #expect(result.transport == .sshFallback)
        #expect(result.fallbackReason == .serverMissing)
    }

    @Test
    func blockedMoshUDPFallsBackWithExactReason() async throws {
        guard let configuration = try Configuration.fromEnvironment(),
              let port = integrationPort(named: "VVTERM_SSH_BLOCKED_UDP_PORT") else { return }

        let result = try await measureStartup(
            configuration: configuration.withPort(port),
            mode: .mosh
        )
        #expect(result.transport == .sshFallback)
        #expect(result.fallbackReason == .udpTimeout)
    }

    @Test @MainActor
    func managedTmuxCreateAndQuietReattachStayOnMosh() async throws {
        guard let configuration = try Configuration.fromEnvironment() else { return }
        let previousKnownHost = KnownHostsManager.shared.entry(
            for: configuration.host,
            port: configuration.port
        )
        defer {
            restoreKnownHost(
                previousKnownHost,
                host: configuration.host,
                port: configuration.port
            )
        }

        let server = Server(
            workspaceId: UUID(),
            name: "DEV-223 integration",
            host: configuration.host,
            port: configuration.port,
            username: configuration.username,
            connectionMode: .mosh,
            authMethod: .sshKey
        )
        let credentials = ServerCredentials(
            serverId: server.id,
            privateKey: configuration.privateKey
        )
        let client = makeIntegrationSSHClient()
        let sessionName = "vvterm_dev223_\(UUID().uuidString.lowercased())"

        do {
            _ = try await client.connect(to: server, credentials: credentials)
            let createCommand = RemoteTmuxCommandBuilder.attachCommand(
                themeStyle: deterministicRemoteSessionThemeStyle,
                sessionName: sessionName,
                workingDirectory: "~",
                lifecycleEnvelope: .make()
            )
            let created = try await client.startShell(
                cols: 80,
                rows: 24,
                startupCommand: createCommand
            )
            try #require(created.transport == .mosh)
            try await awaitFirstData(from: created.stream)
            try await awaitTmuxSession(named: sessionName, using: client)

            let target = "=\(sessionName):"
            let quietCommand = RemoteTerminalBootstrap.shellQuoted("sleep 30")
            let respawnMarker = "__VVTERM_DEV223_RESPAWNED__"
            let respawnOutput = try await client.execute(
                "\(RemoteTerminalBootstrap.shellPathExport()); tmux respawn-pane -k -t \(target) \(quietCommand) && printf %s \(respawnMarker)"
            )
            try #require(respawnOutput.contains(respawnMarker))

            let detachMarker = "__VVTERM_DEV223_DETACHED__"
            let detachOutput = try await client.execute(
                "\(RemoteTerminalBootstrap.shellPathExport()); tmux detach-client -s =\(sessionName) && printf %s \(detachMarker)"
            )
            try #require(detachOutput.contains(detachMarker))
            await client.closeShell(created.id)

            let reattachCommand = RemoteTmuxCommandBuilder.attachExistingCommand(
                themeStyle: deterministicRemoteSessionThemeStyle,
                sessionName: sessionName,
                ownership: .managed,
                lifecycleEnvelope: .make()
            )
            let reattached = try await client.startShell(
                cols: 80,
                rows: 24,
                startupCommand: reattachCommand
            )
            try #require(reattached.transport == .mosh)

            await cleanupTmuxSession(named: sessionName, using: client)
            await client.closeShell(reattached.id)
            await client.disconnect()
        } catch {
            await cleanupTmuxSession(named: sessionName, using: client)
            await client.disconnect()
            throw error
        }
    }

    @Test @MainActor
    func managedTmuxCreateAndReattachStayAliveOnStandardSSH() async throws {
        guard let configuration = try Configuration.fromEnvironment() else { return }
        let previousKnownHost = KnownHostsManager.shared.entry(
            for: configuration.host,
            port: configuration.port
        )
        defer {
            restoreKnownHost(
                previousKnownHost,
                host: configuration.host,
                port: configuration.port
            )
        }

        let client = makeIntegrationSSHClient()
        let (server, credentials) = makeStandardConnection(configuration: configuration)
        let sessionName = "vvterm_dev239_\(UUID().uuidString.lowercased())"

        do {
            _ = try await client.connect(to: server, credentials: credentials)
            let createCommand = RemoteTmuxCommandBuilder.attachCommand(
                themeStyle: deterministicRemoteSessionThemeStyle,
                sessionName: sessionName,
                workingDirectory: "~",
                lifecycleEnvelope: .make()
            )
            let shell = try await client.startShell(
                cols: 80,
                rows: 24,
                startupCommand: createCommand
            )
            try #require(shell.transport == .ssh)
            try await awaitFirstData(from: shell.stream)
            try await awaitTmuxSession(named: sessionName, using: client)

            try await Task.sleep(for: .milliseconds(750))
            let paneMarker = "__VVTERM_DEV239_PANE__"
            let paneState = try await client.execute(
                "\(RemoteTerminalBootstrap.shellPathExport()); tmux list-panes -t =\(sessionName): -F '#{pane_dead}:#{pane_current_command}' && printf %s \(paneMarker)"
            )
            let createdPaneStates = tmuxPaneStates(in: paneState, before: paneMarker)
            #expect(!createdPaneStates.isEmpty)
            #expect(createdPaneStates.allSatisfy { $0.split(separator: ":", maxSplits: 1).first == "0" })
            #expect(paneState.contains(paneMarker))

            let detachMarker = "__VVTERM_DEV239_DETACHED__"
            let detachOutput = try await client.execute(
                "\(RemoteTerminalBootstrap.shellPathExport()); tmux detach-client -s =\(sessionName) && printf %s \(detachMarker)"
            )
            try #require(detachOutput.contains(detachMarker))
            await client.closeShell(shell.id)

            let reattachCommand = RemoteTmuxCommandBuilder.attachExistingCommand(
                themeStyle: deterministicRemoteSessionThemeStyle,
                sessionName: sessionName,
                ownership: .managed,
                lifecycleEnvelope: .make()
            )
            let reattached = try await client.startShell(
                cols: 80,
                rows: 24,
                startupCommand: reattachCommand
            )
            try #require(reattached.transport == .ssh)
            try await awaitFirstData(from: reattached.stream)
            try await Task.sleep(for: .milliseconds(750))

            let reattachPaneMarker = "__VVTERM_DEV239_REATTACHED_PANE__"
            let reattachedPaneState = try await client.execute(
                "\(RemoteTerminalBootstrap.shellPathExport()); tmux list-panes -t =\(sessionName): -F '#{pane_dead}:#{pane_current_command}' && printf %s \(reattachPaneMarker)"
            )
            let reattachedPaneStates = tmuxPaneStates(
                in: reattachedPaneState,
                before: reattachPaneMarker
            )
            #expect(!reattachedPaneStates.isEmpty)
            #expect(reattachedPaneStates.allSatisfy { $0.split(separator: ":", maxSplits: 1).first == "0" })
            #expect(reattachedPaneState.contains(reattachPaneMarker))

            _ = try await client.execute(
                "\(RemoteTerminalBootstrap.shellPathExport()); tmux detach-client -s =\(sessionName)"
            )
            await client.closeShell(reattached.id)
            await cleanupTmuxSession(named: sessionName, using: client)
            await client.disconnect()
        } catch {
            await cleanupTmuxSession(named: sessionName, using: client)
            await client.disconnect()
            throw error
        }
    }
}
