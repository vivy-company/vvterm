import Foundation
import Testing
@testable import VVTerm

@MainActor
struct ServerDeletionCleanupRelayTests: TerminalTabManagerTestSupport {
    @Test
    func boundRelayDisconnectsPersistedTabsForDeletedServer() async throws {
        let manager = TerminalTestComposition.makeManager()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let files = RemoteFileTabManager(defaults: defaults)
        let browser = RemoteFileBrowserStore(defaults: defaults)
        let stats = StatsTabManager(defaults: defaults)
        let deleted = Server(workspaceId: UUID(), name: "Deleted", host: "example.org", username: "user")
        let deletedServerID = deleted.id
        let file = try #require(files.openTab(for: deleted, hasProAccess: true))
        browser.prepareNewTab(file, duplicating: nil)
        _ = stats.openTab(for: deleted.id)
        let retainedServerID = UUID()
        installTab(
            TerminalTab(serverId: deletedServerID, title: "Deleted"),
            in: manager
        )
        installTab(
            TerminalTab(serverId: retainedServerID, title: "Retained"),
            in: manager
        )
        _ = stats.openTab(for: retainedServerID)
        let relay = ServerDeletionCleanupRelay()

        relay.bind(to: SessionListActions(
            tabManager: manager, fileTabs: files, fileBrowser: browser, statsTabs: stats
        ))
        relay.handleServerDeletion(deletedServerID)

        #expect(manager.sessionState.tabs(for: deletedServerID).isEmpty)
        #expect(manager.sessionState.tabs(for: retainedServerID).count == 1)
        #expect(RemoteFileTabManager(defaults: defaults).tabs(for: deleted.id).isEmpty)
        #expect(RemoteFileBrowserStore(defaults: defaults).persistedStates[file.id.uuidString] == nil)
        #expect(StatsTabManager(defaults: defaults).serverIdsWithOpenTabs == [retainedServerID])
        await manager.resetForTesting()
    }
}
