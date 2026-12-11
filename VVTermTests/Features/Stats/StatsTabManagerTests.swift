import Foundation
import Testing
@testable import VVTerm

@MainActor
struct StatsTabManagerTests {
    @Test
    func openIsIdempotentAndCloseRemovesTab() throws {
        let suite = "stats-tabs-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let manager = StatsTabManager(defaults: defaults)
        let serverID = UUID()

        #expect(!manager.hasOpenTab(for: serverID))
        #expect(manager.tab(for: serverID) == nil)

        let first = manager.openTab(for: serverID)
        let second = manager.openTab(for: serverID)
        #expect(first == second)
        #expect(manager.hasOpenTab(for: serverID))
        #expect(manager.serverIdsWithOpenTabs == [serverID])

        let removed = manager.closeTab(for: serverID)
        #expect(removed == first)
        #expect(!manager.hasOpenTab(for: serverID))
        #expect(manager.serverIdsWithOpenTabs.isEmpty)
    }

    @Test
    func openTabsPersistAcrossInstancesAndClearOnDisconnect() throws {
        let suite = "stats-tabs-persist-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let serverID = UUID()
        let firstManager = StatsTabManager(defaults: defaults)
        let opened = firstManager.openTab(for: serverID)

        let restoredManager = StatsTabManager(defaults: defaults)
        #expect(restoredManager.tab(for: serverID) == opened)

        restoredManager.disconnect(serverId: serverID)
        let afterDisconnect = StatsTabManager(defaults: defaults)
        #expect(!afterDisconnect.hasOpenTab(for: serverID))
    }
}
