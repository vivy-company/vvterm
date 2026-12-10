import Foundation

@MainActor
extension EternalTerminalRuntimeDependencies {
    static func live(
        resumeStore: any EternalTerminalResumeStoring,
        remoteSessions: any TerminalRemoteSessionServicing,
        sshClientFactory: SSHClientFactory
    ) -> Self {
        Self(
            remoteSessionKiller: LiveEternalTerminalRemoteSessionKiller(
                remoteSessions: remoteSessions
            ),
            sessionPreparer: LiveEternalTerminalSessionPreparer(
                resumeStore: resumeStore,
                sshClientFactory: sshClientFactory
            )
        )
    }
}

private nonisolated struct LiveEternalTerminalRemoteSessionKiller: EternalTerminalRemoteSessionKilling {
    let remoteSessions: any TerminalRemoteSessionServicing

    func killSession(_ identifier: RemoteSessionIdentifier, using client: SSHClient) async {
        await remoteSessions.killSession(identifier, using: client, runtime: nil)
    }
}
