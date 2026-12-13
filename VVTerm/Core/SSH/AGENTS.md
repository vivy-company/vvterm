# SSH and remote sessions

Resolve the environment through `SSHClient.remoteEnvironment()`. Build commands with `RemoteShellProfile` and `RemoteTerminalBootstrap`. Keep shell syntax out of UI and session orchestration, and file-browser policy out of the transport.

Runtime fallback must preserve saved preferences. Use the Windows psmux backend for compatible Windows sessions. Never apply VVTerm configuration to external sessions.
