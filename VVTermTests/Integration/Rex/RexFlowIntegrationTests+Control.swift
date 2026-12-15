import Foundation
import RexClient
import RexCore
import Testing
@testable import VVTerm

extension RexFlowIntegrationTests {
    @Test @MainActor func inputAndRepeatedFocusRestoreTheLatestPaneSize() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SWIFT_REX_TEST_SOCKET"])
        let endpoint = try RexEndpoint.direct(host: path, port: 443)
        let host = try await RexEndpoint.connect(endpoint)
        let block = try await host.create().terminal
        try await host.attach(block.sessionID)
        _ = try await host.claim(block, mode: .take)
        try await host.resize(block, columns: 160, rows: 48)

        let client = try await RexEndpoint.connect(endpoint)
        let runtime = try RexTerminalRuntime(client: client, block: block, ownership: .external)
        let manager = TerminalTestComposition.makeManager()
        let server = Server(workspaceId: UUID(), name: "Rex", host: path, port: 443, username: "", connectionMode: .rex)
        let tab = try await manager.openTab(for: server)
        let pane = tab.rootPaneId
        let route = SSHClient.testing()
        let transport = manager.transportCoordinator
        let token = try #require(transport.beginShellStart(for: pane, client: route))
        try await route.registerRexShell(runtime)
        let shell = try await runtime.start(columns: 80, rows: 24, pixelSize: nil)
        let registered = await transport.registerSSHClient(
            route, shellId: shell.id, startToken: token, for: pane, serverId: server.id, transportState: .rex
        )
        try #require(registered)
        transport.finishShellStart(for: pane, client: route, startToken: token)
        let queue = transport.lifetime.writeQueue(for: pane)

        // Wait for the ownership notification on the other connection.
        func waitForOwner(local: Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while await runtime.ownsTerminalSize != local, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(await runtime.ownsTerminalSize == local)
        }

        try await waitForOwner(local: true)
        _ = try await host.claim(block, mode: .take)
        try await waitForOwner(local: false)
        try await runtime.resize(columns: 90, rows: 25, pixelSize: nil)
        transport.sendSSHInput(Data("a".utf8), for: pane)
        await queue.waitForPendingWrites()
        let typing = try await host.call(.terminalSize, on: block).payload
        #expect(typing["owner"]?.string == client.welcome.clientID)
        #expect(typing["columns"] == 90 && typing["rows"] == 25)

        for _ in 0..<2 {
            try await waitForOwner(local: true)
            _ = try await host.claim(block, mode: .take)
            try await waitForOwner(local: false)
            manager.focusPane(in: tab, paneId: pane)
            await queue.waitForPendingWrites()
            let focused = try await host.call(.terminalSize, on: block).payload
            #expect(focused["owner"]?.string == client.welcome.clientID)
            #expect(focused["columns"] == 90 && focused["rows"] == 25)
        }
        await route.disconnect()
        try await host.destroy(block.sessionID)
        await host.close()
    }
}
