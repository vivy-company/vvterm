import Foundation

nonisolated struct RemoteTerminalEnvironmentVariable: Hashable, Sendable {
    let name: String
    let value: String
}

nonisolated enum RemoteTerminalType: String, Hashable, Sendable {
    case xterm256Color = "xterm-256color"
    case xtermGhostty = "xterm-ghostty"
}

nonisolated enum RemoteShellLaunchPlan: Hashable, Sendable {
    case shell
    case exec(String)
    case unsupportedStartupCommand
}

nonisolated enum RemoteWorkingDirectoryRestoreFailure: String, LocalizedError, Sendable {
    case emptyPath
    case unsupportedShell
    case invalidWindowsPath
    case literalCmdPathRequiresPowerShell

    var errorDescription: String? {
        switch self {
        case .emptyPath:
            return String(localized: "The saved working directory is empty.")
        case .unsupportedShell:
            return String(localized: "The remote shell does not support working-directory restoration.")
        case .invalidWindowsPath:
            return String(localized: "The saved Windows working directory contains invalid characters.")
        case .literalCmdPathRequiresPowerShell:
            return String(localized: "This literal cmd.exe path requires PowerShell, but PowerShell is unavailable.")
        }
    }
}

nonisolated enum RemoteWorkingDirectoryRestorePlan: Equatable, Sendable {
    case command(String)
    case keepDefault(RemoteWorkingDirectoryRestoreFailure)

    var command: String? {
        guard case .command(let command) = self else { return nil }
        return command
    }
}
