import Foundation

/// ServerManager outlives individual sessions and is itself used by their dependencies.
@MainActor
final class ServerDeletionCleanupRelay {
    private var cleanup: ((UUID) -> Void)?

    func bind(to actions: SessionListActions) {
        cleanup = { [weak manager = actions.tabManager, weak files = actions.fileTabs,
                     weak browser = actions.fileBrowser, weak stats = actions.statsTabs,
                     weak runtime = actions.statsRuntimeStore] id in
            guard let manager, let files, let browser else { return }
            SessionListActions(
                tabManager: manager, fileTabs: files, fileBrowser: browser,
                statsTabs: stats, statsRuntimeStore: runtime
            ).disconnect(serverID: id)
        }
    }

    func handleServerDeletion(_ serverID: UUID) {
        cleanup?(serverID)
    }
}
