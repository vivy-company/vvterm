import Foundation
import Testing
@testable import VVTerm

extension HerdrRemoteSessionBackendTests {
    @Test
    func reattachUsesExplicitOwnershipAndCannotRunAnInitialAction() throws {
        let attachment = RemoteSessionAttachment(
            identifier: try identifier("managed"),
            ownership: .managed
        )
        let request = RemoteSessionLaunchRequest(
            intent: .attach(attachment),
            workingDirectory: "~",
            lifecycleEnvelope: deterministicRemoteSessionLifecycleEnvelope,
            transport: .ssh,
            themeStyle: deterministicRemoteSessionThemeStyle
        )
        let command = try HerdrRemoteSessionCommandBuilder.launchCommand(
            request: request,
            runtime: runtime()
        )

        #expect(command.contains("vvtermHerdrReadOwnership"))
        #expect(command.contains("vvtermHerdrOwnership"))
        #expect(command.contains("'managed'"))
        #expect(!command.contains("pane run"))
        #expect(!command.contains("/bin/sh -lc '/bin/sh -lc"))
    }

    @Test
    func listStopDeleteAndPresenceUseDocumentedCommands() throws {
        let runtime = try runtime()
        let identifier = try identifier("work-1")
        let list = try HerdrRemoteSessionCommandBuilder.listCommand(runtime: runtime)
        let stop = try HerdrRemoteSessionCommandBuilder.stopCommand(
            identifier: identifier,
            runtime: runtime
        )
        let delete = try HerdrRemoteSessionCommandBuilder.deleteCommand(
            identifier: identifier,
            runtime: runtime
        )
        let presence = try HerdrRemoteSessionCommandBuilder.presenceProbe(
            identifier: identifier,
            runtime: runtime
        )

        #expect(list.contains("'session' 'list' '--json'"))
        #expect(list.contains(HerdrRemoteSessionCommandBuilder.managedOwnershipMarkerPrefix))
        #expect(stop.contains("'session' 'stop' 'work-1' '--json'"))
        #expect(delete.contains("'session' 'delete' 'work-1' '--json'"))
        #expect(presence.command.contains("'status' 'server'"))
        #expect(throws: SSHError.self) {
            try HerdrRemoteSessionCommandBuilder.deleteCommand(
                identifier: self.identifier("default"),
                runtime: runtime
            )
        }
    }

    #if os(macOS)
    @Test(arguments: [
        ("printf '%s\\n' 'status: running'", "running"),
        ("printf '%s\\n' 'status: not running'", "stopped"),
        ("printf '%s\\n' 'status: running' 'version: 0.9.0' 'endpoint_compatible: yes' 'private_protocol: 17' 'private_protocol_compatible: yes' 'socket: /tmp/herdr.sock'", "running"),
        ("printf '%s\\n' 'status: not running' 'socket: /tmp/herdr.sock'", "stopped"),
        ("(printf '%s\\n' 'status: running' 'version: 0.9.0'; exit 1)", "unknown"),
        ("printf 'status: running\\n%0600d\\n' 0", "unknown"),
        ("printf '%s\\n' 'status: running elsewhere'", "unknown"),
        ("printf '%s\\n' 'unexpected'", "unknown")
    ])
    func statusClassificationIsStrict(command: String, expected: String) throws {
        let script = """
        \(HerdrRemoteSessionCommandBuilder.sessionStatusClassificationScript(
            statusCommand: command
        ))
        printf '%s' "$vvtermHerdrRuntimeState"
        """
        let execution = try runShell(script)

        #expect(execution.status == 0)
        #expect(execution.output == expected)
    }
    #endif

    func availability(
        backend: HerdrRemoteSessionBackend,
        output: Result<String, Error>
    ) async -> RemoteSessionAvailability {
        let executor = HerdrProbeExecutor(output)
        return await backend.availability(in: .fallbackPOSIX) { command in
            try await executor.run(command)
        }
    }

    func probeOutput(version: String) -> String {
        """
        \(HerdrRemoteSessionCommandBuilder.availableMarker)
        \(HerdrRemoteSessionCommandBuilder.pathMarker)/opt/tools/herdr
        herdr \(version)
        """
    }

    func sessionFixture(managedNames: [String]) -> String {
        let json = #"{"sessions":[{"default":true,"name":"default","running":false,"session_dir":"/home/me/.config/herdr","socket_path":"/home/me/.config/herdr/herdr.sock"},{"default":false,"name":"vvterm-user-created","running":true,"session_dir":"/home/me/.config/herdr/sessions/vvterm-user-created","socket_path":"/home/me/.config/herdr/sessions/vvterm-user-created/herdr.sock"},{"default":false,"name":"managed-stopped","running":false,"session_dir":"/home/me/.config/herdr/sessions/managed-stopped","socket_path":"/home/me/.config/herdr/sessions/managed-stopped/herdr.sock"},{"default":false,"name":"managed-live","running":true,"session_dir":"/home/me/.config/herdr/sessions/managed-live","socket_path":"/home/me/.config/herdr/sessions/managed-live/herdr.sock"}]}"#
        let markers = managedNames.map {
            HerdrRemoteSessionCommandBuilder.managedOwnershipMarkerPrefix + $0
        }
        return ([json] + markers).joined(separator: "\n")
    }

    func identifier(_ rawValue: String) throws -> RemoteSessionIdentifier {
        try RemoteSessionIdentifier(backendIdentifier: .herdr, validating: rawValue)
    }

    func runtime(
        version: String = "0.7.5"
    ) throws -> RemoteSessionRuntime {
        RemoteSessionRuntime(probe: RemoteSessionProbe(
            backendIdentifier: .herdr,
            executable: try RemoteSessionExecutable(validating: "/opt/tools/herdr"),
            implementationVariant: "herdr",
            rawVersion: "herdr \(version)",
            semanticVersion: RemoteSessionSemanticVersion(version),
            shellFamily: .posix,
            shellExecutable: "/bin/zsh"
        ))
    }

    #if os(macOS)
    private func runShell(_ command: String) throws -> (status: Int32, output: String) {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.standardOutput = output
        process.standardError = output
        try process.run()
        process.waitUntilExit()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
    #endif
}
