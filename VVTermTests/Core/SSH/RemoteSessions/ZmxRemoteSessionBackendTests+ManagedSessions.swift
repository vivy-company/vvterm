import Foundation
import Testing
@testable import VVTerm

extension ZmxRemoteSessionBackendTests {
    @Test
    func managedCreationAcceptsAMultilineInitialCommand() throws {
        let request = RemoteSessionLaunchRequest(
            intent: .ensureManaged(
                identifier: try identifier("multiline"),
                initialCommand: "cd /srv/project\nprintf '%s\\n' ready"
            ),
            workingDirectory: "/srv/project",
            lifecycleEnvelope: deterministicRemoteSessionLifecycleEnvelope,
            transport: .ssh,
            themeStyle: deterministicRemoteSessionThemeStyle
        )

        let command = try ZmxRemoteSessionCommandBuilder.launchCommand(
            request: request,
            runtime: runtime()
        )

        #expect(command.contains("/bin/sh -lc"))
        #expect(command.contains("cd /srv/project"))
        #expect(command.contains("ready"))
    }

    @Test
    func attachExistingChecksPresenceAndKillUsesForce() throws {
        let attachment = RemoteSessionAttachment(
            identifier: try identifier("shared"),
            ownership: .external
        )
        let request = RemoteSessionLaunchRequest(
            intent: .attach(attachment),
            workingDirectory: "~",
            lifecycleEnvelope: deterministicRemoteSessionLifecycleEnvelope,
            transport: .ssh,
            themeStyle: deterministicRemoteSessionThemeStyle
        )

        let launch = try ZmxRemoteSessionCommandBuilder.launchCommand(
            request: request,
            runtime: runtime()
        )
        let kill = try ZmxRemoteSessionCommandBuilder.killCommand(
            identifier: attachment.identifier,
            runtime: runtime()
        )

        #expect(launch.contains("if env '-u' 'ZMX_SESSION'"))
        #expect(!launch.contains("set . 'vvterm_owner=managed'"))
        #expect(!launch.contains("printf startup"))
        #expect(kill.contains("'kill' 'shared' '--force'"))
    }

    @Test
    func managedReattachRestoresItsExplicitOwnershipLabel() throws {
        let request = RemoteSessionLaunchRequest(
            intent: .attach(RemoteSessionAttachment(
                identifier: try identifier("legacy-managed"),
                ownership: .managed
            )),
            workingDirectory: "~",
            lifecycleEnvelope: deterministicRemoteSessionLifecycleEnvelope,
            transport: .ssh,
            themeStyle: deterministicRemoteSessionThemeStyle
        )

        let launch = try ZmxRemoteSessionCommandBuilder.launchCommand(
            request: request,
            runtime: runtime()
        )

        #expect(launch.contains("'set' 'legacy-managed' 'vvterm_owner=managed'"))
        #expect(!launch.contains("printf startup"))
    }

    @Test
    func tmuxAdapterUsesResolvedAbsoluteExecutable() throws {
        let identifier = try RemoteSessionIdentifier(
            backendIdentifier: .tmux,
            validating: "managed"
        )
        let runtime = RemoteSessionRuntime(probe: RemoteSessionProbe(
            backendIdentifier: .tmux,
            executable: try RemoteSessionExecutable(validating: "/opt/tools/tmux"),
            implementationVariant: "unix-tmux",
            rawVersion: "tmux 3.5a",
            semanticVersion: RemoteSessionSemanticVersion("3.5"),
            shellFamily: .posix,
            shellExecutable: "/bin/zsh"
        ))
        let request = RemoteSessionLaunchRequest(
            intent: .ensureManaged(identifier: identifier, initialCommand: nil),
            workingDirectory: "~",
            lifecycleEnvelope: deterministicRemoteSessionLifecycleEnvelope,
            transport: .ssh,
            themeStyle: deterministicRemoteSessionThemeStyle
        )

        let plan = try TmuxRemoteSessionBackend(tmux: RemoteTmuxManager())
            .launchPlan(for: request, runtime: runtime)

        #expect(plan.command.contains("'/opt/tools/tmux'"))
    }

    func identifier(_ rawValue: String) throws -> RemoteSessionIdentifier {
        try RemoteSessionIdentifier(backendIdentifier: .zmx, validating: rawValue)
    }

    func runtime(executablePath: String = "/opt/homebrew/bin/zmx") throws -> RemoteSessionRuntime {
        RemoteSessionRuntime(probe: RemoteSessionProbe(
            backendIdentifier: .zmx,
            executable: try RemoteSessionExecutable(validating: executablePath),
            implementationVariant: "zmx",
            rawVersion: "zmx 0.7.0",
            semanticVersion: RemoteSessionSemanticVersion("0.7.0"),
            shellFamily: .posix,
            shellExecutable: "/bin/zsh"
        ))
    }
}
