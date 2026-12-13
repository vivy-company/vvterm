#if os(macOS)
import Foundation
import Testing
@testable import VVTerm

extension RemoteTmuxManagerLocalIntegrationTests {
    @Test(.enabled(if:
        FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/tmux")
            && FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/fish")
    ))
    func managedCreationAndReattachScopeConfigurationToManagedSession() throws {
        let installedTmux = "/opt/homebrew/bin/tmux"
        let installedFish = "/opt/homebrew/bin/fish"
        let temporaryDirectory = FileManager.default.temporaryDirectory
        let root = temporaryDirectory
            .appendingPathComponent("vvterm-dev220-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let configDirectory = home.appendingPathComponent(".vvterm", isDirectory: true)
        let config = configDirectory.appendingPathComponent("tmux.conf")
        let fixtureConfig = root.appendingPathComponent("fixture.conf")
        let socket = temporaryDirectory.appendingPathComponent(
            "v220-\(UUID().uuidString.prefix(4))"
        )
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        try Data("set -g remain-on-exit on\n".utf8).write(to: fixtureConfig)
        try Data(
            """
            set -g status off
            set -g history-limit 10000
            set -g mouse on
            set -g set-titles on
            set -g set-titles-string "#{pane_title}"
            set -g default-terminal "xterm-ghostty"
            set -g mode-style "fg=black,bg=green"
            set-environment -g TERM_PROGRAM "vvterm"
            bind -n WheelUpPane if -F '#{alternate_on}' 'send-keys -M' 'copy-mode -eH'
            """.utf8
        ).write(to: config)
        defer {
            try? FileManager.default.removeItem(at: socket)
            try? FileManager.default.removeItem(at: root)
        }

        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment.removeValue(forKey: "TMUX")

        let externalSession = "external"
        let managedSession = "vvterm_managed"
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
                "-s", externalSession
            ],
            environment: environment
        ))
        let customOptions = [
            "status": "on",
            "history-limit": "100000",
            "mouse": "off",
            "set-titles": "off",
            "set-titles-string": "EXTERNAL #{session_name}",
            "base-index": "3",
            "default-terminal": "tmux-256color",
            "mode-style": "fg=yellow,bg=blue",
            "default-command": "sleep 0.4; exit 42"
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
        try requireSuccess(runTmux(
            installedTmux,
            socket: socket,
            arguments: ["set-environment", "-g", "TERM_PROGRAM", "external-terminal"],
            environment: environment
        ))
        try requireSuccess(runTmux(
            installedTmux,
            socket: socket,
            arguments: ["bind-key", "-n", "WheelUpPane", "send-keys", "-M"],
            environment: environment
        ))

        let beforeOptions = try globalOptions(
            Array(customOptions.keys),
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let beforeEnvironment = try globalEnvironment(
            "TERM_PROGRAM",
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let beforeBinding = try rootBinding(
            "WheelUpPane",
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )

        let managedCreate = RemoteTmuxCommandBuilder.attachCommand(
            themeStyle: deterministicRemoteSessionThemeStyle,
            sessionName: managedSession,
            workingDirectory: "/tmp",
            lifecycleEnvelope: deterministicRemoteSessionLifecycleEnvelope
        )
        let legacySocketScopedCreate = """
        tmux() {
          for vvtermArgument in "$@"; do
            if [ "$vvtermArgument" = "-e" ] || [ "$vvtermArgument" = "-T" ]; then
              return 1
            fi
          done
          \(installedTmux) -S '\(socket.path)' "$@"
        }
        \(managedCreate)
        """
        let loginShellCommand = RemoteTerminalBootstrap.wrapPOSIXShellCommand(
            legacySocketScopedCreate
        )
        let createResult = try run(
            installedFish,
            ["-c", loginShellCommand],
            environment: environment
        )
        try requireSuccess(createResult)
        Thread.sleep(forTimeInterval: 0.6)

        let sessionProbe = try runTmux(
            installedTmux,
            socket: socket,
            arguments: ["has-session", "-t", "=\(managedSession)"],
            environment: environment
        )
        guard sessionProbe.status == 0 else {
            throw NSError(
                domain: "RemoteTmuxManagerLocalIntegrationTests",
                code: Int(sessionProbe.status),
                userInfo: [
                    NSLocalizedDescriptionKey: """
                    Managed startup output:\n\(createResult.output)
                    Session probe output:\n\(sessionProbe.output)
                    """
                ]
            )
        }

        let managedWindowOptions = [
            "allow-passthrough",
            "allow-set-title",
            "mode-style",
            "scroll-on-clear"
        ]
        let initialWindowTarget = try tmuxFormatValue(
            "window_id",
            target: managedSession,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let initialPaneStartCommand = try tmuxFormatValue(
            "pane_start_command",
            target: initialWindowTarget,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let initialWindowOptions = try windowOptions(
            managedWindowOptions,
            target: initialWindowTarget,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let externalWindowTarget = try tmuxFormatValue(
            "window_id",
            target: externalSession,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let externalWindowOptions = try windowOptions(
            managedWindowOptions,
            target: externalWindowTarget,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let externalHistoryLimit = try tmuxFormatValue(
            "history_limit",
            target: externalSession,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        try requireSuccess(runTmux(
            installedTmux,
            socket: socket,
            arguments: [
                "link-window", "-d",
                "-s", "\(externalSession):",
                "-t", "\(managedSession):"
            ],
            environment: environment
        ))
        try requireSuccess(runTmux(
            installedTmux,
            socket: socket,
            arguments: ["select-window", "-t", "\(managedSession):\(externalWindowTarget)"],
            environment: environment
        ))
        let linkedExternalHistoryLimit = try tmuxFormatValue(
            "history_limit",
            target: externalSession,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        #expect(linkedExternalHistoryLimit == externalHistoryLimit)

        let managedReattach = RemoteTmuxCommandBuilder.attachExistingCommand(
            themeStyle: deterministicRemoteSessionThemeStyle,
            sessionName: managedSession,
            ownership: .managed,
            lifecycleEnvelope: deterministicRemoteSessionLifecycleEnvelope
        )
        let socketScopedReattach = """
        tmux() {
          \(installedTmux) -S '\(socket.path)' "$@"
        }
        \(managedReattach)
        """
        _ = try run("/bin/sh", ["-c", socketScopedReattach], environment: environment)
        #expect(try windowOptions(
            managedWindowOptions,
            target: externalWindowTarget,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        ) == externalWindowOptions)
        let reattachedExternalHistoryLimit = try tmuxFormatValue(
            "history_limit",
            target: externalSession,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        #expect(reattachedExternalHistoryLimit == externalHistoryLimit)

        let newWindow = try runTmux(
            installedTmux,
            socket: socket,
            arguments: [
                "new-window", "-d", "-P",
                "-F", "#{window_id}",
                "-t", "\(managedSession):",
                "sleep 86400"
            ],
            environment: environment
        )
        try requireSuccess(newWindow)
        let newWindowTarget = newWindow.output.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!newWindowTarget.isEmpty)
        #expect(try windowOptions(
            managedWindowOptions,
            target: newWindowTarget,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        ) == initialWindowOptions)
        let externalStatus = try tmuxFormatValue(
            "status",
            target: externalSession,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let managedStatus = try tmuxFormatValue(
            "status",
            target: newWindowTarget,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let managedMouse = try tmuxFormatValue(
            "mouse",
            target: newWindowTarget,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let managedHistoryLimit = try tmuxFormatValue(
            "history_limit",
            target: newWindowTarget,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let initialWindowIndex = try tmuxFormatValue(
            "window_index",
            target: initialWindowTarget,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let managedColorTerm = try sessionEnvironment(
            "COLORTERM",
            session: managedSession,
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let managedWindows = try runTmux(
            installedTmux,
            socket: socket,
            arguments: ["list-windows", "-t", managedSession, "-F", "#{window_name}"],
            environment: environment
        )
        try requireSuccess(managedWindows)

        let afterOptions = try globalOptions(
            Array(customOptions.keys),
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let afterEnvironment = try globalEnvironment(
            "TERM_PROGRAM",
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )
        let afterBinding = try rootBinding(
            "WheelUpPane",
            tmux: installedTmux,
            socket: socket,
            environment: environment
        )

        #expect(afterOptions == beforeOptions)
        #expect(afterEnvironment == beforeEnvironment)
        #expect(afterBinding == beforeBinding)
        #expect(externalStatus == "on")
        #expect(managedStatus == "off")
        #expect(managedMouse == "1")
        #expect(managedHistoryLimit == "10000")
        #expect(initialWindowIndex == "3")
        #expect(managedColorTerm == "COLORTERM=truecolor")
        #expect(!managedWindows.output.contains("__vvterm_bootstrap__"))
        #expect(initialPaneStartCommand.contains("/bin/sh -lc"))
        #expect(!initialPaneStartCommand.contains("sleep 0.4"))
    }
}
#endif
