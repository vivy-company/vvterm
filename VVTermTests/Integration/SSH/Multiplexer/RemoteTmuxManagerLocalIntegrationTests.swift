#if os(macOS)
import Foundation
import Testing
@testable import VVTerm

@Suite(.serialized)
struct RemoteTmuxManagerLocalIntegrationTests {
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/tmux")))
    func externalAttachPreservesRealTmuxGlobalOptions() throws {
        let installedTmux = "/opt/homebrew/bin/tmux"

        let temporaryDirectory = FileManager.default.temporaryDirectory
        let root = temporaryDirectory
            .appendingPathComponent("vvterm-dev218-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let managedConfigDirectory = home.appendingPathComponent(".vvterm", isDirectory: true)
        let managedConfig = managedConfigDirectory.appendingPathComponent("tmux.conf")
        let fixtureConfig = root.appendingPathComponent("fixture.conf")
        // tmux's default socket suffix exceeds the Unix socket limit inside XCTest's
        // long sandbox path, so the fixture uses a short explicit socket.
        let socket = temporaryDirectory.appendingPathComponent(
            "v218-\(UUID().uuidString.prefix(4))"
        )
        try FileManager.default.createDirectory(
            at: managedConfigDirectory,
            withIntermediateDirectories: true
        )
        try Data("set -g remain-on-exit on\n".utf8).write(to: fixtureConfig)
        try Data("set -g status off\n".utf8).write(to: managedConfig)
        defer {
            try? FileManager.default.removeItem(at: socket)
            try? FileManager.default.removeItem(at: root)
        }

        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment.removeValue(forKey: "TMUX")

        let sessionName = "external's;session"
        defer {
            _ = try? runTmux(
                installedTmux,
                socket: socket,
                arguments: ["kill-server"],
                environment: environment
            )
        }

        try requireSuccess(runTmux(
            installedTmux,
            socket: socket,
            arguments: [
                "-f", fixtureConfig.path,
                "new-session", "-d",
                "-s", sessionName
            ],
            environment: environment
        ))
        let customOptions = [
            "status": "on",
            "status-right": "#(date +%s) external-status",
            "history-limit": "100000",
            "mouse": "off",
            "default-terminal": "tmux-256color"
        ]
        for (option, value) in customOptions {
            try setGlobalOption(
                option,
                to: value,
                tmux: installedTmux,
                socket: socket,
                environment: environment
            )
        }
        try setGlobalArrayOption(
            "terminal-features",
            to: "xterm*:extkeys",
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        try setServerOption(
            "extended-keys",
            to: "off",
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        try setGlobalArrayOption(
            "terminal-overrides",
            to: "*256col*:Tc",
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )

        let options = [
            "status",
            "status-right",
            "history-limit",
            "mouse",
            "default-terminal",
            "terminal-features",
            "terminal-overrides"
        ]
        let before = try globalOptions(
            options,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let extendedKeysBefore = try serverOption(
            "extended-keys",
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )

        let externalAttach = RemoteTmuxCommandBuilder.attachExistingCommand(
            themeStyle: deterministicRemoteSessionThemeStyle,
            sessionName: sessionName,
            ownership: .external,
            lifecycleEnvelope: deterministicRemoteSessionLifecycleEnvelope
        )
        let socketScopedAttach = """
        tmux() {
          \(installedTmux) -S '\(socket.path)' "$@"
        }
        \(externalAttach)
        """
        let attachResult = try run(
            "/bin/sh",
            ["-c", socketScopedAttach],
            environment: environment
        )
        let detached = RemoteSessionLifecycleMarker.sequence(
            envelope: deterministicRemoteSessionLifecycleEnvelope,
            event: .detached
        )
        let ended = RemoteSessionLifecycleMarker.sequence(
            envelope: deterministicRemoteSessionLifecycleEnvelope,
            event: .terminated
        )
        #expect(attachResult.output.contains(detached))
        #expect(!attachResult.output.contains(ended))

        let after = try globalOptions(
            options,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let extendedKeysAfter = try serverOption(
            "extended-keys",
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        #expect(after == before)
        #expect(extendedKeysAfter == extendedKeysBefore)
    }
}
#endif
