import Foundation
import Testing
@testable import VVTerm

@MainActor
struct SessionListEntryTests {
    @Test
    func eternalTerminalDetailsUseConfiguredTransportUntilConnected() async throws {
        let manager = TerminalTestComposition.makeManager()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var server = Server(workspaceId: UUID(), name: "ET", host: "example.invalid", username: "test")
        server.connectionMode = .eternalTerminal
        let tab = TerminalTab(serverId: server.id, title: "Shell")
        let pane = TerminalPaneState(paneId: tab.rootPaneId, tabId: tab.id, serverId: server.id)
        manager.sessionState.install(tab, paneState: pane, select: true)
        let files = RemoteFileTabManager(defaults: defaults)
        let browser = RemoteFileBrowserStore(defaults: defaults)
        func transport() -> ShellTransport? {
            SessionListEntry.entries(server: server, tabManager: manager, fileTabs: files, fileBrowser: browser)
                .first?.panes.first?.transport
        }
        #expect(transport() == .eternalTerminal)
        manager.updatePaneState(tab.rootPaneId, connectionState: .disconnected)
        #expect(transport() == .eternalTerminal)
        manager.updatePaneState(tab.rootPaneId, connectionState: .connected)
        #expect(transport() == .ssh)
        manager.sessionState.updatePane(tab.rootPaneId) { $0.transportState = .eternalTerminal }
        #expect(transport() == .eternalTerminal)
        await manager.resetForTesting()
    }
}
