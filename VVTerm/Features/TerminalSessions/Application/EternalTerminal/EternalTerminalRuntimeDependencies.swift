import Foundation

nonisolated protocol EternalTerminalRemoteSessionKilling: Sendable {
    func killSession(_ identifier: RemoteSessionIdentifier, using client: SSHClient) async
}

nonisolated struct EternalTerminalRuntimeDependencies: Sendable {
    private let remoteSessionKiller: any EternalTerminalRemoteSessionKilling
    let sessionPreparer: any EternalTerminalSessionPreparing

    init(
        remoteSessionKiller: any EternalTerminalRemoteSessionKilling,
        sessionPreparer: any EternalTerminalSessionPreparing
    ) {
        self.remoteSessionKiller = remoteSessionKiller
        self.sessionPreparer = sessionPreparer
    }

    func killRemoteSession(
        _ identifier: RemoteSessionIdentifier,
        using client: SSHClient
    ) async {
        await remoteSessionKiller.killSession(identifier, using: client)
    }
}

#if DEBUG
extension EternalTerminalRuntimeDependencies {
    static var testing: Self {
        Self(
            remoteSessionKiller: NoOpEternalTerminalRemoteSessionKiller(),
            sessionPreparer: UnavailableEternalTerminalSessionPreparer()
        )
    }
}

private actor NoOpEternalTerminalRemoteSessionKiller: EternalTerminalRemoteSessionKilling {
    func killSession(_ identifier: RemoteSessionIdentifier, using client: SSHClient) async {}
}

@MainActor
private struct UnavailableEternalTerminalSessionPreparer: EternalTerminalSessionPreparing {
    func prepareSession(
        request: EternalTerminalSessionRequest,
        startupPlanProvider: @Sendable @escaping (SSHClient) async throws -> TerminalShellStartupPlan,
        isCurrentOwner: @MainActor @Sendable @escaping () -> Bool
    ) async throws -> PreparedEternalTerminalSession {
        throw CancellationError()
    }

    func discardResumeState(for paneId: UUID) throws {}
}
#endif
