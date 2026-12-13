#if os(macOS)
import Foundation
import Testing
@testable import VVTerm

extension RemoteTmuxManagerLocalIntegrationTests {
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/fish")))
    func posixWrapperPreservesLiteralBackticksThroughFish() throws {
        let expected = "before`literal`after"
        let script = "printf '%s' \(RemoteTerminalBootstrap.shellQuoted(expected))"
        let command = RemoteTerminalBootstrap.wrapPOSIXShellCommand(script)
        let result = try run(
            "/opt/homebrew/bin/fish",
            ["-c", command],
            environment: ProcessInfo.processInfo.environment
        )

        try requireSuccess(result)
        #expect(result.output == expected)
    }

    func setGlobalOption(
        _ option: String,
        to value: String,
        tmux: String,
        socket: URL,
        environment: [String: String]
    ) throws {
        try requireSuccess(runTmux(
            tmux,
            socket: socket,
            arguments: ["set-option", "-g", option, value],
            environment: environment
        ))
    }

    func setGlobalArrayOption(
        _ option: String,
        to value: String,
        tmux: String,
        socket: URL,
        environment: [String: String]
    ) throws {
        try requireSuccess(runTmux(
            tmux,
            socket: socket,
            arguments: ["set-option", "-gu", option],
            environment: environment
        ))
        try requireSuccess(runTmux(
            tmux,
            socket: socket,
            arguments: ["set-option", "-g", "\(option)[0]", value],
            environment: environment
        ))
    }

    func setServerOption(
        _ option: String,
        to value: String,
        tmux: String,
        socket: URL,
        environment: [String: String]
    ) throws {
        try requireSuccess(runTmux(
            tmux,
            socket: socket,
            arguments: ["set-option", "-s", option, value],
            environment: environment
        ))
    }

    func globalOptions(
        _ options: [String],
        tmux: String,
        socket: URL,
        environment: [String: String]
    ) throws -> [String: String] {
        try Dictionary(uniqueKeysWithValues: options.map { option in
            let result = try runTmux(
                tmux,
                socket: socket,
                arguments: ["show-options", "-g", option],
                environment: environment
            )
            try requireSuccess(result)
            return (option, result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        })
    }

    func windowOptions(
        _ options: [String],
        target: String,
        tmux: String,
        socket: URL,
        environment: [String: String]
    ) throws -> [String: String] {
        try Dictionary(uniqueKeysWithValues: options.map { option in
            let result = try runTmux(
                tmux,
                socket: socket,
                arguments: ["show-options", "-wv", "-t", target, option],
                environment: environment
            )
            try requireSuccess(result)
            return (option, result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        })
    }

    func serverOption(
        _ option: String,
        tmux: String,
        socket: URL,
        environment: [String: String]
    ) throws -> String {
        let result = try runTmux(
            tmux,
            socket: socket,
            arguments: ["show-options", "-s", option],
            environment: environment
        )
        try requireSuccess(result)
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func tmuxFormatValue(
        _ option: String,
        target: String,
        tmux: String,
        socket: URL,
        environment: [String: String]
    ) throws -> String {
        let result = try runTmux(
            tmux,
            socket: socket,
            arguments: ["display-message", "-p", "-t", target, "#{\(option)}"],
            environment: environment
        )
        try requireSuccess(result)
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func globalEnvironment(
        _ variable: String,
        tmux: String,
        socket: URL,
        environment: [String: String]
    ) throws -> String {
        let result = try runTmux(
            tmux,
            socket: socket,
            arguments: ["show-environment", "-g", variable],
            environment: environment
        )
        try requireSuccess(result)
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func sessionEnvironment(
        _ variable: String,
        session: String,
        tmux: String,
        socket: URL,
        environment: [String: String]
    ) throws -> String {
        let result = try runTmux(
            tmux,
            socket: socket,
            arguments: ["show-environment", "-t", session, variable],
            environment: environment
        )
        try requireSuccess(result)
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func rootBinding(
        _ key: String,
        tmux: String,
        socket: URL,
        environment: [String: String]
    ) throws -> String {
        let result = try runTmux(
            tmux,
            socket: socket,
            arguments: ["list-keys", "-T", "root", key],
            environment: environment
        )
        try requireSuccess(result)
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func runTmux(
        _ executable: String,
        socket: URL,
        arguments: [String],
        environment: [String: String]
    ) throws -> CommandResult {
        try run(
            executable,
            ["-S", socket.path] + arguments,
            environment: environment
        )
    }

    func requireSuccess(_ result: CommandResult) throws {
        guard result.status == 0 else {
            throw NSError(
                domain: "RemoteTmuxManagerLocalIntegrationTests",
                code: Int(result.status),
                userInfo: [NSLocalizedDescriptionKey: result.output]
            )
        }
    }

    func run(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String]
    ) throws -> CommandResult {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return CommandResult(
            status: process.terminationStatus,
            output: String(decoding: data, as: UTF8.self)
        )
    }

    struct CommandResult {
        let status: Int32
        let output: String
    }
}
#endif
