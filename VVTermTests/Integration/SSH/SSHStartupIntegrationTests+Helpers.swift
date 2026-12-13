import Foundation
import Testing
@testable import VVTerm

extension SSHStartupIntegrationTests {
    var shellStartupCases: [(
        stage: SSHSession.ShellStartupStage,
        startupCommand: String?
    )] {
        [
            (.channelOpenRetry, nil),
            (.ptyRequest, nil),
            (.shellRequest, nil),
            (.shellRequest, "exec /bin/sh"),
            (.processRequestStarted, "exec /bin/sh"),
        ]
    }

    func restoreKnownHost(
        _ entry: KnownHostsManager.Entry?,
        host: String,
        port: Int
    ) {
        if let entry {
            KnownHostsManager.shared.save(entry: entry)
        } else {
            KnownHostsManager.shared.remove(host: host, port: port)
        }
    }

    func makeStandardConnection(
        configuration: Configuration
    ) -> (Server, ServerCredentials) {
        let server = Server(
            workspaceId: UUID(),
            name: "SSH integration",
            host: configuration.host,
            port: configuration.port,
            username: configuration.username,
            connectionMode: .standard,
            authMethod: .sshKey
        )
        return (
            server,
            ServerCredentials(serverId: server.id, privateKey: configuration.privateKey)
        )
    }

    func measureStartup(
        configuration: Configuration,
        mode: SSHConnectionMode
    ) async throws -> StartupResult {
        let server = Server(
            workspaceId: UUID(),
            name: "DEV-209 integration",
            host: configuration.host,
            port: configuration.port,
            username: configuration.username,
            connectionMode: mode,
            authMethod: .sshKey
        )
        let credentials = ServerCredentials(
            serverId: server.id,
            privateKey: configuration.privateKey
        )
        let client = makeIntegrationSSHClient()
        let startedAt = ContinuousClock.now

        do {
            _ = try await client.connect(to: server, credentials: credentials)
            let shell = try await client.startShell(
                cols: 80,
                rows: 24,
                startupCommand: "printf '__VVTERM_DEV209_READY__\\n'; exec /bin/sh -l"
            )
            try await awaitFirstData(from: shell.stream)
            let elapsed = milliseconds(startedAt.duration(to: .now))
            await client.disconnect()
            return StartupResult(
                transport: shell.transport,
                fallbackReason: shell.fallbackReason,
                elapsedMilliseconds: elapsed
            )
        } catch {
            await client.disconnect()
            throw error
        }
    }

    func measureStartups(
        count: Int,
        configuration: Configuration,
        mode: SSHConnectionMode
    ) async throws -> [StartupResult] {
        var results: [StartupResult] = []
        results.reserveCapacity(count)
        for _ in 0..<count {
            results.append(
                try await measureStartup(configuration: configuration, mode: mode)
            )
        }
        return results
    }

    func reportBenchmark(name: String, results: [StartupResult]) {
        guard let cold = results.first else { return }
        let warm = results.dropFirst().map(\.elapsedMilliseconds).sorted()
        guard let slowTail = warm.last else { return }
        let median = warm[warm.count / 2]
        print(
            "DEV209 benchmark transport=\(name) coldMs=\(cold.elapsedMilliseconds) warmMedianMs=\(median) warmSlowTailMs=\(slowTail)"
        )
    }

    func awaitFirstData(from stream: TerminalOutputStream) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for await data in stream where !data.isEmpty {
                    return
                }
                throw IntegrationError.noTerminalData
            }
            group.addTask {
                try await Task.sleep(for: .seconds(12))
                throw SSHError.timeout
            }
            guard try await group.next() != nil else {
                throw IntegrationError.noTerminalData
            }
            group.cancelAll()
        }
    }

    func awaitTmuxSession(
        named sessionName: String,
        using client: SSHClient
    ) async throws {
        let existsMarker = "__VVTERM_DEV223_TMUX_EXISTS__"
        let probe = "\(RemoteTerminalBootstrap.shellPathExport()); tmux has-session -t =\(sessionName) 2>/dev/null && printf %s \(existsMarker)"
        for _ in 0..<100 {
            let output = try? await client.execute(probe, timeout: .seconds(1))
            if output?.contains(existsMarker) == true {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw SSHError.timeout
    }

    func tmuxPaneStates(in output: String, before marker: String) -> [String] {
        let paneOutput = output.components(separatedBy: marker).first ?? output
        return paneOutput
            .split(whereSeparator: \Character.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    func cleanupTmuxSession(named sessionName: String, using client: SSHClient) async {
        _ = try? await client.execute(
            "\(RemoteTerminalBootstrap.shellPathExport()); tmux kill-session -t =\(sessionName) 2>/dev/null"
        )
    }

    func milliseconds(_ duration: Duration) -> Int {
        let components = duration.components
        let value = Double(components.seconds) * 1_000
            + Double(components.attoseconds) / 1_000_000_000_000_000
        guard value.isFinite, value > 0 else { return 0 }
        let rounded = value.rounded()
        guard rounded < Double(Int.max) else { return Int.max }
        return Int(rounded)
    }

    func integrationPort(named name: String) -> Int? {
        guard let rawValue = ProcessInfo.processInfo.environment[name],
              let port = Int(rawValue),
              (1...65_535).contains(port) else { return nil }
        return port
    }
}
