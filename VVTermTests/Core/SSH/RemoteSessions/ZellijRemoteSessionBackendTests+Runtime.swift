import Foundation
import Testing
@testable import VVTerm

extension ZellijRemoteSessionBackendTests {
    @Test
    func runtimeRejectsOldVersionsAndDeclaresStartupSupport() throws {
        #expect(ZellijRemoteSessionBackend().metadata.managedStartupCommandSupport == .supported)
        #expect(throws: SSHError.self) {
            try ZellijRemoteSessionBackend().launchPlan(
                for: launchRequest(
                    intent: .ensureManaged(
                        identifier: self.identifier("managed"),
                        initialCommand: nil
                    )
                ),
                runtime: self.runtime(version: "0.44.2")
            )
        }
    }

    #if os(macOS)
    @Test
    func externalListingIncludesOnlyProvenLiveSessions() throws {
        let fixture = try makeFixture(mode: "external")
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let command = try ZellijRemoteSessionCommandBuilder.listCommand(
            scope: .userVisible,
            runtime: runtime(executablePath: fixture.executable.path)
        )

        let result = try runPOSIXScript(command, environment: fixture.environment)
        let sessions = try ZellijRemoteSessionParser.parseSessionList(result.output)

        #expect(result.status == 0, Comment(rawValue: result.error))
        #expect(sessions.map(\.id.rawValue) == ["live", "vvterm-user-created"])
        #expect(sessions.map(\.attachment.ownership) == [.external, .external])
        #expect(sessions.map(\.cleanupDisposition) == [.inUse, .safeToDelete])
    }

    @Test
    func managedListingRequiresAnOwnershipMarker() throws {
        let fixture = try makeFixture(mode: "managed")
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let socket = fixture.directory.appendingPathComponent("socket", isDirectory: true)
        try makeManagedSocketDirectory(socket, ownedSessions: ["managed-live"])
        let rawCommand = try ZellijRemoteSessionCommandBuilder.listCommand(
            scope: .managedCleanup,
            runtime: runtime(executablePath: fixture.executable.path)
        )
        let command = commandUsingManagedSocket(socket, rawCommand: rawCommand)

        let result = try runPOSIXScript(command, environment: fixture.environment)
        let sessions = try ZellijRemoteSessionParser.parseSessionList(result.output)

        #expect(result.status == 0, Comment(rawValue: result.error))
        #expect(sessions.map(\.id.rawValue) == ["managed-live"])
        #expect(sessions.allSatisfy { $0.attachment.ownership == .managed })
        #expect(sessions.first?.cleanupDisposition == .safeToDelete)
    }

    @Test(arguments: ["oversized", "too-many"])
    func listingRejectsUnboundedRemoteData(_ mode: String) throws {
        let fixture = try makeFixture(mode: mode)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let command = try ZellijRemoteSessionCommandBuilder.listCommand(
            scope: .userVisible,
            runtime: runtime(executablePath: fixture.executable.path)
        )

        let result = try runPOSIXScript(command, environment: fixture.environment)

        #expect(result.status != 0)
        #expect(result.output.utf8.count <= ZellijRemoteSessionParser.maximumOutputBytes)
    }

    @Test
    func managedCreationIgnoresLongTMPDIRAndDoesNotBootstrapShellText() throws {
        let fixture = try makeFixture(mode: "creation")
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let socket = fixture.directory.appendingPathComponent("socket", isDirectory: true)
        try makeManagedSocketDirectory(socket, ownedSessions: [])
        let longTemporaryDirectory = fixture.directory.appendingPathComponent(
            String(repeating: "long-path-", count: 20),
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: longTemporaryDirectory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        let sentinel = fixture.directory.appendingPathComponent("must-not-exist")
        let startupCommand = """
        printf '"quote" \\ slash ☃'; $(touch \(sentinel.path)); `touch \(sentinel.path)`
        exec $SHELL -l
        """
        let rawCommand = try launchCommand(
            intent: .ensureManaged(
                identifier: identifier("managed"),
                initialCommand: startupCommand
            ),
            executablePath: fixture.executable.path,
            workingDirectory: fixture.directory.path
        )
        let command = commandUsingManagedSocket(socket, rawCommand: rawCommand)
        var environment = fixture.environment
        environment["TMPDIR"] = longTemporaryDirectory.path

        let result = try runPOSIXScript(command, environment: environment)
        let capturedLayout = try String(
            contentsOf: fixture.directory.appendingPathComponent("layout"),
            encoding: .utf8
        )

        #expect(result.status == 0, Comment(rawValue: result.error))
        #expect(!FileManager.default.fileExists(atPath: sentinel.path))
        #expect(capturedLayout.contains("layout { pane command=\"/bin/sh\""))
        #expect(capturedLayout.contains("\\n"))
        #expect(capturedLayout.contains("$(touch"))
        #expect(capturedLayout.contains("`touch"))
        #expect(capturedLayout.contains("☃"))
    }

    @Test
    func twoConcurrentCreatorsDispatchOneNativeCreation() throws {
        let fixture = try makeFixture(mode: "creation")
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let socket = fixture.directory.appendingPathComponent("socket", isDirectory: true)
        try makeManagedSocketDirectory(socket, ownedSessions: [])
        let rawCommand = try launchCommand(
            intent: .ensureManaged(
                identifier: identifier("managed"),
                initialCommand: "printf once; exec $SHELL -l"
            ),
            executablePath: fixture.executable.path,
            workingDirectory: fixture.directory.path
        )
        let command = commandUsingManagedSocket(socket, rawCommand: rawCommand)
        let concurrentScript = """
        (\(command)) >/dev/null 2>&1 & vvtermFirst=$!
        (\(command)) >/dev/null 2>&1 & vvtermSecond=$!
        wait "$vvtermFirst"; vvtermFirstStatus=$?
        wait "$vvtermSecond"; vvtermSecondStatus=$?
        printf '%s:%s' "$vvtermFirstStatus" "$vvtermSecondStatus"
        """

        let result = try runPOSIXScript(
            concurrentScript,
            environment: fixture.environment
        )
        let creationLog = try String(
            contentsOf: fixture.directory.appendingPathComponent("creations"),
            encoding: .utf8
        )

        #expect(result.output == "0:0", Comment(rawValue: result.error))
        #expect(creationLog.split(whereSeparator: \.isNewline).count == 1)
    }

    @Test
    func failedCreatorNeverDeletesAConcurrentOrPreexistingSession() throws {
        let command = try launchCommand(
            intent: .ensureManaged(
                identifier: identifier("managed"),
                initialCommand: "printf once"
            )
        )

        #expect(!command.contains("delete-session"))
        #expect(!command.contains("kill-session"))
        #expect(command.contains("vvtermZellijCreateStatus"))
        #expect(command.contains("vvtermZellijState"))
    }

    @Test
    func managedKillRequiresOwnershipAndRemovesMarkerAfterSuccess() throws {
        let command = try ZellijRemoteSessionCommandBuilder.killManagedCommand(
            identifier: identifier("managed"),
            runtime: runtime()
        )

        #expect(command.contains("vvtermZellijOwnershipMarker"))
        #expect(command.contains("'kill-session' 'managed'"))
        #expect(command.contains("rm -f"))
        #expect(command.contains("ZELLIJ_SOCKET_DIR="))
    }
    #endif

    func availability(
        output: Result<String, Error>
    ) async -> RemoteSessionAvailability {
        let executor = ZellijProbeExecutor(output)
        return await ZellijRemoteSessionBackend().availability(in: .fallbackPOSIX) { command in
            try await executor.run(command)
        }
    }

    func probeOutput(version: String) -> String {
        """
        \(ZellijRemoteSessionCommandBuilder.availableMarker)
        \(ZellijRemoteSessionCommandBuilder.pathMarker)/opt/tools/zellij
        zellij \(version)
        """
    }

    func launchCommand(
        intent: RemoteSessionLaunchIntent,
        executablePath: String = "/opt/tools/zellij",
        workingDirectory: String = "/srv/default"
    ) throws -> String {
        try ZellijRemoteSessionBackend().launchPlan(
            for: launchRequest(
                intent: intent,
                workingDirectory: workingDirectory
            ),
            runtime: runtime(executablePath: executablePath)
        ).command
    }

    func launchRequest(
        intent: RemoteSessionLaunchIntent,
        workingDirectory: String = "/srv/default"
    ) -> RemoteSessionLaunchRequest {
        RemoteSessionLaunchRequest(
            intent: intent,
            workingDirectory: workingDirectory,
            lifecycleEnvelope: deterministicRemoteSessionLifecycleEnvelope,
            transport: .ssh,
            themeStyle: deterministicRemoteSessionThemeStyle
        )
    }

    func identifier(_ rawValue: String) throws -> RemoteSessionIdentifier {
        try RemoteSessionIdentifier(backendIdentifier: .zellij, validating: rawValue)
    }

    func runtime(
        version: String = "0.45.0",
        executablePath: String = "/opt/tools/zellij"
    ) throws -> RemoteSessionRuntime {
        let parsedVersion = try #require(RemoteSessionSemanticVersion(version))
        return RemoteSessionRuntime(probe: RemoteSessionProbe(
            backendIdentifier: .zellij,
            executable: try RemoteSessionExecutable(validating: executablePath),
            implementationVariant: "zellij",
            rawVersion: "zellij \(version)",
            semanticVersion: parsedVersion,
            shellFamily: .posix,
            shellExecutable: "/bin/zsh"
        ))
    }

    #if os(macOS)
    private func makeFixture(
        mode: String
    ) throws -> (directory: URL, executable: URL, environment: [String: String]) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        let bundle = Bundle(for: ZellijFixtureBundleToken.self)
        let executable = try #require(
            bundle.url(
                forResource: "zellij-fixture",
                withExtension: "sh",
                subdirectory: "Core/SSH/RemoteSessions/Fixtures"
            ) ?? bundle.url(forResource: "zellij-fixture", withExtension: "sh")
        )
        var environment = ProcessInfo.processInfo.environment
        environment["VVTERM_ZELLIJ_FIXTURE_DIR"] = directory.path
        environment["VVTERM_ZELLIJ_FIXTURE_MODE"] = mode
        return (directory, executable, environment)
    }

    private func makeManagedSocketDirectory(
        _ socket: URL,
        ownedSessions: [String]
    ) throws {
        let ownership = socket
            .appendingPathComponent(".vvterm", isDirectory: true)
            .appendingPathComponent("owned", isDirectory: true)
        let locks = socket
            .appendingPathComponent(".vvterm", isDirectory: true)
            .appendingPathComponent("locks", isDirectory: true)
        for directory in [socket, ownership, locks] {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directory.path
            )
        }
        for session in ownedSessions {
            let marker = ownership.appendingPathComponent(session)
            try "managed-v1\n".write(to: marker, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: marker.path
            )
        }
    }

    private func commandUsingManagedSocket(
        _ socket: URL,
        rawCommand: String
    ) -> String {
        let production = "ZELLIJ_SOCKET_DIR=\"/tmp/vvterm-zellij-$vvtermZellijUID\""
        let escapedProduction = production
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
        let replacement = "ZELLIJ_SOCKET_DIR=\\\"\(socket.path)\\\""
        precondition(rawCommand.contains(escapedProduction))
        return rawCommand.replacingOccurrences(of: escapedProduction, with: replacement)
    }

    private func runPOSIXScript(
        _ script: String,
        environment: [String: String]? = nil
    ) throws -> (status: Int32, output: String, error: String) {
        let process = Process()
        let output = Pipe()
        let error = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.environment = environment
        process.standardOutput = output
        process.standardError = error
        try process.run()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(
                decoding: output.fileHandleForReading.readDataToEndOfFile(),
                as: UTF8.self
            ),
            String(
                decoding: error.fileHandleForReading.readDataToEndOfFile(),
                as: UTF8.self
            )
        )
    }
    #endif
}
