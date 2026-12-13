#if os(macOS)
import Foundation
import Testing
@testable import VVTerm

@MainActor
struct MacSessionListStatsTabTests {
    @Test(arguments: ConnectionViewTabID.allCases, [false, true])
    func staleConnectionRequestsCannotReopenDeletedServers(view: ConnectionViewTabID, pro: Bool) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let files = RemoteFileTabManager(defaults: defaults)
        let state = TerminalTestComposition.makeManager().sessionState
        let removed = UUID()
        for available in [Set<UUID>(), [UUID()]] {
            #expect(throws: CancellationError.self) {
                try SessionListActions.validateAccess(
                    to: removed, view: view, state: state, files: files, stats: nil,
                    available: available, hasProAccess: pro
                )
            }
        }
    }

    @Test
    func freeAccessAllowsOneServerAcrossAllViewsAndOneTabPerKind() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let files = RemoteFileTabManager(defaults: defaults)
        let stats = StatsTabManager(defaults: defaults)
        let state = TerminalTestComposition.makeManager().sessionState
        let server = Server(workspaceId: UUID(), name: "Test", host: "test.example", username: "user")
        let other = UUID()
        func check(_ id: UUID, _ view: ConnectionViewTabID, pro: Bool = false) throws {
            try SessionListActions.validateAccess(to: id, view: view, state: state, files: files,
                                                  stats: stats, available: [server.id, other], hasProAccess: pro)
        }
        _ = stats.openTab(for: server.id)
        try check(server.id, .terminal)
        #expect(throws: SessionListActions.OpenError.tabLimit) { try check(other, .files) }
        stats.disconnect(serverId: server.id)
        _ = files.openTab(for: server, hasProAccess: false)
        try check(server.id, .terminal)
        #expect(throws: SessionListActions.OpenError.fileTabLimit) { try check(server.id, .files) }
        #expect(throws: SessionListActions.OpenError.tabLimit) { try check(other, .terminal) }
        #expect(throws: SessionListActions.OpenError.tabLimit) { try check(other, .stats) }
        try check(other, .terminal, pro: true)
        try SessionListActions.validateAccess(
            to: other, view: .terminal, state: state, files: files, stats: stats,
            available: [other], hasProAccess: false
        )
        state.createTab(serverId: server.id, title: "Shell", sourcePaneId: nil,
                        sourceWorkingDirectory: nil, remoteSessionStatus: .off)
        #expect(throws: SessionListActions.OpenError.tabLimit) { try check(server.id, .terminal) }
        try check(server.id, .terminal, pro: true)
        // A restored terminal for a removed server must not use the free allowance.
        try SessionListActions.validateAccess(
            to: other, view: .terminal, state: state, files: files, stats: stats,
            available: [other], hasProAccess: false
        )
    }

    @Test
    func onlyAmbiguousDisconnectedPanesNeedCheckpointLookup() {
        var pane = TerminalPaneState(paneId: UUID(), tabId: UUID(), serverId: UUID())
        var reads = 0
        func checkpoint() -> Bool { reads += 1; return true }
        func status() -> SessionConnectionStatus {
            SessionConnectionStatus(pane: pane, hasResumeCheckpoint: checkpoint())
        }
        pane.connectionState = .connected
        #expect(status() == .connected)
        pane.connectionState = .disconnected
        pane.disconnectReason = .sessionEnded
        #expect(status() == .ended)
        pane.disconnectReason = .transportInterrupted
        pane.remoteSessionStatus = .background
        #expect(status() == .resumable)
        #expect(reads == 0)
        pane.remoteSessionStatus = .off
        #expect(status() == .resumable)
        #expect(reads == 1)
    }

    @Test
    func statsTabAppearsInSidebarEntriesSelectsClosesAndReconcilesView() throws {
        let manager = TerminalTestComposition.makeManager()
        let suite = "mac-sessions-stats-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let fileTabs = RemoteFileTabManager(defaults: defaults)
        let fileBrowser = RemoteFileBrowserStore(defaults: defaults)
        let statsTabs = StatsTabManager(defaults: defaults)
        let actions = SessionListActions(
            tabManager: manager,
            fileTabs: fileTabs,
            fileBrowser: fileBrowser,
            statsTabs: statsTabs
        )

        let server = Server(workspaceId: UUID(), name: "Prod", host: "prod.example", username: "root")
        let terminalTab = TerminalTab(serverId: server.id, title: server.name, createdAt: Date(timeIntervalSince1970: 10))
        manager.sessionState.install(
            terminalTab,
            paneState: TerminalPaneState(paneId: terminalTab.rootPaneId, tabId: terminalTab.id, serverId: server.id),
            select: true
        )
        let fileTab = try #require(fileTabs.openTab(for: server, seedPath: "/srv", hasProAccess: true))
        let statsTab = statsTabs.openTab(for: server.id)

        let entries = SessionListEntry.entries(
            server: server,
            tabManager: manager,
            fileTabs: fileTabs,
            fileBrowser: fileBrowser,
            statsTabs: statsTabs
        )
        #expect(entries.map(\.id.view) == [.terminal, .files, .stats])
        var order = SessionTabOrder()
        let moved = order.move(statsTab.id, to: terminalTab.id, orderedIDs: entries.map(\.id.tabID), for: server.id)
        #expect(moved)
        #expect(actions.orderedDestinations(for: server, order: order) == order.ordered(entries, for: server.id).map(\.id))
        #expect(entries[2].id == .stats(serverID: server.id, tabID: statsTab.id))
        #expect(entries[2].title == String(localized: "Activity Monitor"))

        var direct = server
        direct.connectionMode = .rex
        let rexRows = SessionListEntry.entries(
            server: direct, tabManager: manager, fileTabs: fileTabs, fileBrowser: fileBrowser, statsTabs: statsTabs
        )
        #expect(rexRows.map(\.id.view) == [.terminal])
        #expect(actions.orderedDestinations(for: direct, order: order).map(\.view) == [.terminal])

        #expect(actions.select(.stats(serverID: server.id, tabID: statsTab.id)))
        #expect(manager.connectionViewSelections.selection(for: server.id) == .stats)

        // Closing the active Stats tab falls back to the open Terminal tab.
        actions.close(.stats(serverID: server.id, tabID: statsTab.id))
        #expect(!statsTabs.hasOpenTab(for: server.id))
        #expect(manager.connectionViewSelections.selection(for: server.id) == .terminal)
        #expect(!actions.select(.stats(serverID: server.id, tabID: statsTab.id)))

        // Closing the last Terminal tab while selected falls back to the open Files tab.
        actions.close(.terminal(serverID: server.id, tabID: terminalTab.id))
        #expect(manager.sessionState.tabs(for: server.id).isEmpty)
        #expect(manager.connectionViewSelections.selection(for: server.id) == .files)
        #expect(fileTabs.tabs(for: server.id).map(\.id) == [fileTab.id])

        // Re-opening Stats and disconnecting clears everything.
        _ = statsTabs.openTab(for: server.id)
        actions.disconnect(serverID: server.id)
        #expect(fileTabs.tabs(for: server.id).isEmpty)
        #expect(!statsTabs.hasOpenTab(for: server.id))
        #expect(manager.sessionState.tabs(for: server.id).isEmpty)
    }

    @Test
    func fileCloseActionsUseSidebarOrderAndExcludeOtherKinds() {
        let server = UUID()
        let above = SessionDestination.files(serverID: server, tabID: UUID())
        let target = SessionDestination.files(serverID: server, tabID: UUID())
        let below = SessionDestination.files(serverID: server, tabID: UUID())
        let different = SessionDestination.files(serverID: UUID(), tabID: UUID())
        let ordered = [above, .terminal(serverID: server, tabID: UUID()), target, different, below]
        #expect(SessionTabOrder.fileTabs(.above, relativeTo: target, in: ordered) == [above])
        #expect(SessionTabOrder.fileTabs(.below, relativeTo: target, in: ordered) == [below])
        #expect(SessionTabOrder.fileTabs(.others, relativeTo: target, in: ordered) == [above, below])
        #expect(SessionTabOrder.fileTabs(.others, relativeTo: target, in: [above, below]).isEmpty)
    }

    @Test
    func sessionTabOrderPersistsDragReorderPerServer() throws {
        let serverA = UUID()
        let serverB = UUID()
        let tab1 = UUID()
        let tab2 = UUID()
        let tab3 = UUID()

        let entriesA = [
            SessionListEntry(
                id: .terminal(serverID: serverA, tabID: tab1),
                title: "Term 1",
                createdAt: Date(timeIntervalSince1970: 1),
                panes: [],
                fileStatus: nil,
                path: nil
            ),
            SessionListEntry(
                id: .files(serverID: serverA, tabID: tab2),
                title: "/srv",
                createdAt: Date(timeIntervalSince1970: 2),
                panes: [],
                fileStatus: .ready,
                path: "/srv"
            ),
            SessionListEntry(
                id: .stats(serverID: serverA, tabID: tab3),
                title: "Stats",
                createdAt: Date(timeIntervalSince1970: 3),
                panes: [],
                fileStatus: .ready,
                path: nil
            )
        ]

        var order = SessionTabOrder()
        #expect(order.ordered(entriesA, for: serverA).map(\.id.tabID) == [tab1, tab2, tab3])

        let moved = order.move(tab3, to: tab1, orderedIDs: entriesA.map(\.id.tabID), for: serverA)
        #expect(moved)
        #expect(order.ordered(entriesA, for: serverA).map(\.id.tabID) == [tab3, tab1, tab2])

        // Moving via native reorderContainer(before: / end) works for Activity Monitor too.
        let movedToEnd = order.move(
            [.stats(serverID: serverA, tabID: tab3)],
            before: nil,
            in: entriesA,
            for: serverA
        )
        #expect(movedToEnd)
        #expect(order.ordered(entriesA, for: serverA).map(\.id.tabID) == [tab1, tab2, tab3])

        let movedBeforeSecond = order.move(
            [.stats(serverID: serverA, tabID: tab3)],
            before: .files(serverID: serverA, tabID: tab2),
            in: entriesA,
            for: serverA
        )
        #expect(movedBeforeSecond)
        #expect(order.ordered(entriesA, for: serverA).map(\.id.tabID) == [tab1, tab3, tab2])

        // Moving onto itself is a no-op.
        let movedSame = order.move(tab3, to: tab3, orderedIDs: entriesA.map(\.id.tabID), for: serverA)
        #expect(!movedSame)

        // Round-trip through RawRepresentable (AppStorage persistence).
        let restored = SessionTabOrder(rawValue: order.rawValue)
        #expect(restored == order)
        #expect(restored.ordered(entriesA, for: serverA).map(\.id.tabID) == [tab1, tab3, tab2])

        // Other servers stay unaffected.
        let otherEntry = SessionListEntry(
            id: .terminal(serverID: serverB, tabID: UUID()),
            title: "Other",
            createdAt: Date(timeIntervalSince1970: 1),
            panes: [],
            fileStatus: nil,
            path: nil
        )
        #expect(restored.ordered([otherEntry], for: serverB).map(\.id.tabID) == [otherEntry.id.tabID])
    }

    @Test
    func serverStatusIndicatorPrioritizesConnectedOverReadyAndSurfacesFailures() {
        let serverID = UUID()
        let connectedTerminal = SessionListEntry(
            id: .terminal(serverID: serverID, tabID: UUID()),
            title: "Terminal",
            createdAt: .now,
            panes: [
                .init(
                    id: UUID(),
                    title: "zsh",
                    status: .connected,
                    transport: .ssh,
                    remoteSession: "off"
                )
            ],
            fileStatus: nil,
            path: nil
        )
        let readyStats = SessionListEntry(
            id: .stats(serverID: serverID, tabID: UUID()),
            title: "Activity Monitor",
            createdAt: .now,
            panes: [],
            fileStatus: .ready,
            path: nil
        )
        let failedFiles = SessionListEntry(
            id: .files(serverID: serverID, tabID: UUID()),
            title: "/root",
            createdAt: .now,
            panes: [],
            fileStatus: .failed("Permission denied"),
            path: "/root"
        )

        #expect(SessionListEntry.serverStatusIndicator(for: []) == nil)
        #expect(SessionListEntry.serverStatusIndicator(for: [readyStats]) == .ready)
        #expect(SessionListEntry.serverStatusIndicator(for: [connectedTerminal, readyStats]) == .connected)
        #expect(SessionListEntry.serverStatusIndicator(for: [connectedTerminal, failedFiles]) == .failed)
    }
}
#endif
