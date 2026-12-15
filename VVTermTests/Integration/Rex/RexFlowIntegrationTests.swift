import Foundation
import RexClient
import RexCore
import RexTransport
import Testing
@testable import VVTerm

/// Run with scripts/tests/rex_integration.sh and an isolated Rex server.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SWIFT_REX_TEST_SOCKET"] != nil))
struct RexFlowIntegrationTests {
    @Test @MainActor func newTabsShareOneManagedSessionUntilTheLastTabCloses() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SWIFT_REX_TEST_SOCKET"])
        let owner = try await RexEndpoint.connect(RexEndpoint.direct(host: path, port: 443))
        let outside = try await owner.create(label: "VVTerm").terminal
        try await owner.attach(outside.sessionID)
        let manager = TerminalTestComposition.makeManager()
        let route = SSHClient.testing()
        func open(on server: Server) async throws -> RexTerminalRuntime {
            let tab = try await manager.openTab(for: server)
            let plan = try await manager.remoteSessionCoordinator.rexStartupPlan(
                paneID: tab.rootPaneId, server: server, client: route, requestID: UUID(), isCurrent: { true }
            )
            let runtime = try #require(plan.rex)
            _ = try await runtime.start(columns: 80, rows: 24, pixelSize: nil)
            return runtime
        }
        let server = Server(workspaceId: UUID(), name: "Rex", host: path, port: 443, username: "",
                            connectionMode: .rex, remoteSessionStartupBehaviorOverride: .createManaged)
        let first = try await open(on: server)
        let second = try await open(on: server)
        let original = try RexTerminalRuntime.block(for: first.attachment.identifier)
        let next = try RexTerminalRuntime.block(for: second.attachment.identifier)
        #expect(original.sessionID != outside.sessionID)
        #expect(original.sessionID == next.sessionID)
        #expect(original.blockID != next.blockID)
        let anotherServer = Server(workspaceId: UUID(), name: "Other", host: path, port: 443, username: "",
                                   connectionMode: .rex, remoteSessionStartupBehaviorOverride: .createManaged)
        let separate = try await open(on: anotherServer)
        #expect(try RexTerminalRuntime.block(for: separate.attachment.identifier).sessionID != original.sessionID)
        try await separate.terminateManagedBlock()
        try await first.terminateManagedBlock()
        #expect(try await owner.sessions().contains { $0.id == original.sessionID })
        #expect(await second.probe())
        try await second.terminateManagedBlock()
        #expect(try await !owner.sessions().contains { $0.id == original.sessionID })
        // The local tabs still reference a session that disappeared on the server.
        let replacement = try await open(on: server)
        #expect(try RexTerminalRuntime.block(for: replacement.attachment.identifier).sessionID != original.sessionID)
        try await replacement.terminateManagedBlock()
        #expect(try await owner.blocks(in: outside.sessionID).count == 1)
        try await owner.destroy(outside.sessionID)
        await owner.close()
        await route.disconnect()
    }

    @Test @MainActor func closingTabRemovesItsEmptyRexSession() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SWIFT_REX_TEST_SOCKET"])
        let observer = try await RexEndpoint.connect(RexEndpoint.direct(host: path, port: 443))
        let server = Server(workspaceId: UUID(), name: "Rex", host: path, port: 443, username: "",
                            connectionMode: .rex, remoteSessionStartupBehaviorOverride: .createManaged)
        let manager = TerminalTestComposition.makeManager(remoteSessions: RemoteSessionClient(
            registry: .init(backends: [], nativeBackends: [RexRemoteSessionBackend.metadata])
        ))
        let tab = try await manager.openTab(for: server)
        let route = SSHClient.testing()
        let transport = manager.transportCoordinator
        let token = try #require(transport.beginShellStart(for: tab.rootPaneId, client: route))
        let plan = try await manager.remoteSessionCoordinator.rexStartupPlan(
            paneID: tab.rootPaneId, server: server, client: route, requestID: token.id, isCurrent: { true }
        )
        let runtime = try #require(plan.rex)
        let block = try RexTerminalRuntime.block(for: runtime.attachment.identifier)
        let shell = try await runtime.start(columns: 80, rows: 24, pixelSize: nil)
        let registered = await transport.registerSSHClient(
            route, shellId: shell.id, startToken: token, for: tab.rootPaneId,
            serverId: server.id, transportState: .rex
        )
        try #require(registered)
        transport.finishShellStart(for: tab.rootPaneId, client: route, startToken: token)
        #expect(try await observer.sessions().contains { $0.id == block.sessionID })
        manager.closeTab(tab)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while try await observer.sessions().contains(where: { $0.id == block.sessionID }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(try await !observer.sessions().contains { $0.id == block.sessionID })
        await observer.close()
    }

    @Test func closingLastWindowPreservesDetachedBlocks() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SWIFT_REX_TEST_SOCKET"])
        let endpoint = try RexEndpoint.direct(host: path, port: 443)
        let client = try await RexEndpoint.connect(endpoint)
        let runtime = try await RexRemoteSessionBackend.create(using: client, directory: nil, retryKey: UUID())
        let block = try RexTerminalRuntime.block(for: runtime.attachment.identifier)
        _ = try await runtime.start(columns: 80, rows: 24, pixelSize: nil)
        let other = try await RexEndpoint.connect(endpoint)
        try await other.attach(block.sessionID)
        let extra = try await other.newWindow(in: block.sessionID).terminal
        try await other.call(.sessionDetachBlock, [
            "session_id": .string(block.sessionID), "block_id": .string(extra.blockID)
        ])
        try await runtime.terminateManagedBlock()
        await runtime.close()
        #expect(try await other.blocks(in: block.sessionID).map(\.id) == [extra.blockID])
        try await other.destroy(block.sessionID)
        await other.close()
    }

    @Test func restoredWindowLeavesAnExistingSessionIntact() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SWIFT_REX_TEST_SOCKET"])
        let endpoint = try RexEndpoint.direct(host: path, port: 443)
        let other = try await RexEndpoint.connect(endpoint)
        let block = try await other.create(label: "VVTerm").terminal
        try await other.attach(block.sessionID)
        try await other.closeBlock(block)
        let window = try await RexRemoteSessionBackend.newWindow(
            in: block.sessionID, using: RexEndpoint.connect(endpoint), retryKey: UUID()
        )
        let saved = try JSONEncoder().encode(window.attachment)
        await window.close()
        let restored = try await RexRemoteSessionBackend.restore(
            using: RexEndpoint.connect(endpoint),
            attachment: JSONDecoder().decode(RemoteSessionAttachment.self, from: saved)
        )
        _ = try await restored.start(columns: 80, rows: 24, pixelSize: nil)
        try await restored.terminateManagedBlock()
        await restored.close()
        #expect(try await other.blocks(in: block.sessionID).isEmpty)
        try await other.destroy(block.sessionID)
        await other.close()
    }

    @Test func attachingToAnOwnedTerminalUsesLocalGeometryAndKeepsItForHandback() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SWIFT_REX_TEST_SOCKET"])
        let endpoint = try RexEndpoint.direct(host: path, port: 443)
        let host = try await RexEndpoint.connect(endpoint)
        let block = try await host.create().terminal
        try await host.attach(block.sessionID)
        _ = try await host.claim(block, mode: .take)
        try await host.resize(block, columns: 160, rows: 48)

        let client = try await RexEndpoint.connect(endpoint)
        let runtime = try RexTerminalRuntime(client: client, block: block, ownership: .external)
        let pixels = try #require(TerminalPixelSize(width: 640, height: 480))
        _ = try await runtime.start(columns: 80, rows: 24, pixelSize: pixels)
        let attached = try await host.call(.terminalSize, on: block).payload
        #expect(attached["owner"]?.string == client.welcome.clientID)
        #expect(attached["columns"] == 80 && attached["rows"] == 24)
        #expect(attached["cell_width_px"] == 8 && attached["cell_height_px"] == 20)
        try await runtime.resize(columns: 72, rows: 30, pixelSize: nil)
        let resized = try await host.call(.terminalSize, on: block).payload
        #expect(resized["columns"] == 72 && resized["rows"] == 30)

        _ = try await host.claim(block, mode: .take)
        try await runtime.resize(columns: 90, rows: 25, pixelSize: nil)
        let shared = try await host.call(.terminalSize, on: block).payload
        #expect(shared["columns"] == 160 && shared["rows"] == 48)
        try await host.release(block)
        let returned = try await host.call(.terminalSize, on: block).payload
        #expect(returned["columns"] == 90 && returned["rows"] == 25)
        await runtime.close()
        try await host.destroy(block.sessionID)
        await host.close()
    }

    @Test func createWriteResizeDetachAndRestore() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SWIFT_REX_TEST_SOCKET"])
        let endpoint = try RexEndpoint.direct(host: path, port: 443)
        let client = try await RexEndpoint.connect(endpoint)
        let runtime = try await RexRemoteSessionBackend.create(using: client, directory: "/tmp", retryKey: UUID())
        let attachment = runtime.attachment
        let block = try RexTerminalRuntime.block(for: attachment.identifier)
        let route = SSHClient.testing()
        try await route.registerRexShell(runtime)
        let shell = try await runtime.start(columns: 90, rows: 30, pixelSize: nil)
        #expect(shell.transport == .rex)
        #expect(await route.probeLiveTransport(shellId: shell.id, transport: .rex))
        try await route.resize(cols: 97, rows: 32, for: shell.id)
        #expect(try await client.call(.terminalSize, on: block).payload["columns"] == 97)
        try await route.write(Data("printf 'rex-%s\\n' visible\n".utf8), to: shell.id)
        try await readMarker(shell.stream)
        await route.disconnect()

        let next = try await RexEndpoint.connect(endpoint)
        let choices = try await RexRemoteSessionBackend.sessions(using: next).flatMap(\.terminals)
        #expect(choices.contains { $0.id == attachment.identifier })
        let restored = try RexRemoteSessionBackend.restore(using: next, attachment: attachment)
        let reopened = try await restored.start(columns: 97, rows: 32, pixelSize: nil)
        try await readMarker(reopened.stream)
        try await restored.terminateManagedBlock()
        #expect(try await !next.sessions().contains { $0.id == block.sessionID })
        await restored.close()
    }

    @Test @MainActor func paneReusesTheSavedBlockAndReportsRemoval() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SWIFT_REX_TEST_SOCKET"])
        let server = Server(workspaceId: UUID(), name: "Rex", host: path, port: 443, username: "",
                            connectionMode: .rex, remoteSessionEnabledOverride: true,
                            remoteSessionBackendIdentifier: .rex, remoteSessionStartupBehaviorOverride: .createManaged)
        let manager = TerminalTestComposition.makeManager()
        let tab = try await manager.openTab(for: server)
        let coordinator = manager.remoteSessionCoordinator
        let route = SSHClient.testing()
        func prepare() async throws -> RexTerminalRuntime {
            let plan = try await coordinator.rexStartupPlan(
                paneID: tab.rootPaneId, server: server, client: route, requestID: UUID(), isCurrent: { true }
            )
            #expect(plan.command == nil)
            return try #require(plan.rex)
        }
        let first = try await prepare()
        let attachment = try #require(coordinator.attachment(for: tab.rootPaneId)?.attachment)
        #expect(first.attachment == attachment)
        _ = try await first.start(columns: 80, rows: 24, pixelSize: nil)
        await route.closeShell(first.id)
        let second = try await prepare()
        #expect(second.attachment == attachment)
        _ = try await second.start(columns: 80, rows: 24, pixelSize: nil)
        try await route.terminateRexBlock(attachment.identifier)
        await route.closeShell(second.id)
        let removed = try await prepare()
        await #expect(throws: RexConnectionError.self) {
            _ = try await removed.start(columns: 80, rows: 24, pixelSize: nil)
        }
        await route.disconnect()
    }

    @Test func browserReadsForegroundProgramAndTitleForTheRightBlock() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SWIFT_REX_TEST_SOCKET"])
        let endpoint = try RexEndpoint.direct(host: path, port: 443)
        let owner = try await RexEndpoint.connect(endpoint)
        let first = try await owner.create(label: "Build").terminal
        try await owner.attach(first.sessionID)
        let second = try await owner.newWindow(in: first.sessionID).terminal
        try await owner.write("printf '\\033]2;Compile examples\\007'; exec sleep 60\n", to: second)
        let browser = try await RexEndpoint.connect(endpoint)
        let target = try RexTerminalRuntime.identifier(for: second)
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while try await owner.call(.terminalProcess, on: second).payload["foreground"]?["name"]?.string != "sleep" {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(25))
        }
        let sessions = try await RexRemoteSessionBackend.sessions(using: browser)
        let group = try #require(sessions.first { $0.id == first.sessionID })
        let terminal = try #require(group.terminals.first { $0.id == target })
        #expect(terminal.program == "sleep")
        #expect(terminal.title == "Compile examples")
        #expect(group.terminals.first { $0.id != target }?.program != "sleep")
        try await owner.destroy(first.sessionID)
        await browser.close()
        await owner.close()
    }

    @Test @MainActor func browserListsOtherClientsAndOpensTheChosenWindow() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SWIFT_REX_TEST_SOCKET"])
        let owner = try await RexEndpoint.connect(RexEndpoint.direct(host: path, port: 443))
        let outside = try await owner.create(label: "Build host").terminal
        try await owner.attach(outside.sessionID)
        let second = try await owner.newWindow(in: outside.sessionID).terminal
        let server = Server(workspaceId: UUID(), name: "Rex", host: path, port: 443, username: "",
                            connectionMode: .rex, remoteSessionStartupBehaviorOverride: .createManaged)
        let manager = TerminalTestComposition.makeManager()
        let original = try await manager.openTab(for: server)
        let tab = try await manager.openTab(for: server, browseRex: true)
        let coordinator = manager.remoteSessionCoordinator
        let route = SSHClient.testing()
        let requestID = UUID()
        let opening = Task {
            try await coordinator.rexStartupPlan(
                paneID: tab.rootPaneId, server: server, client: route, requestID: requestID, isCurrent: { true }
            )
        }
        defer { opening.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while coordinator.attachPrompt == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let prompt = try #require(coordinator.attachPrompt)
        #expect(!prompt.allowsPlainShell)
        let group = try #require(prompt.rexSessions.first { $0.id == outside.sessionID })
        #expect(group.label == "Build host")
        #expect(group.terminals.count == 2)
        let target = try RexTerminalRuntime.identifier(for: second)
        #expect(group.terminals.contains { $0.id == target })
        coordinator.resolvePrompt(requestID: requestID, selection: .attachExisting(
            RemoteSessionAttachment(identifier: target, ownership: .external)
        ))
        let plan = try await opening.value
        let runtime = try #require(plan.rex)
        #expect(runtime.attachment.identifier == target)
        #expect(coordinator.attachment(for: original.rootPaneId) == nil)
        let shell = try await runtime.start(columns: 80, rows: 24, pixelSize: nil)
        try await owner.write("printf 'rex-%s\\n' visible\n", to: second)
        try await readMarker(shell.stream)
        await route.disconnect()
        #expect(try await owner.blocks(in: outside.sessionID).count == 2)
        try await owner.destroy(outside.sessionID)
        await owner.close()
    }

    @Test func lossOfControlEndsTheTerminalStream() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SWIFT_REX_TEST_SOCKET"])
        let client = try await RexEndpoint.connect(RexEndpoint.direct(host: path, port: 443))
        let runtime = try await RexRemoteSessionBackend.create(using: client, directory: nil, retryKey: UUID())
        let shell = try await runtime.start(columns: 80, rows: 24, pixelSize: nil)
        await client.close()
        try await SSHClient.runWithDeadline(.seconds(5)) {
            for await _ in shell.stream {}
        }
        #expect(await !runtime.exited)
        await runtime.close()
    }

    @Test func externalBlockSurvivesClose() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SWIFT_REX_TEST_SOCKET"])
        let endpoint = try RexEndpoint.direct(host: path, port: 443)
        let owner = try await RexEndpoint.connect(endpoint)
        let first = try await owner.create(label: "duplicate").terminal
        try await owner.attach(first.sessionID)
        let other = try await owner.create(label: "duplicate").terminal
        try await owner.attach(other.sessionID)
        let guest = try await RexEndpoint.connect(endpoint)
        let groups = try await RexRemoteSessionBackend.sessions(using: guest)
        #expect(groups.filter { $0.label == "duplicate" }.count == 2)
        let ids = Set(groups.flatMap(\.terminals).map(\.id))
        #expect(ids.contains(try RexTerminalRuntime.identifier(for: first)))
        #expect(ids.contains(try RexTerminalRuntime.identifier(for: other)))
        let runtime = try RexTerminalRuntime(client: guest, block: first, ownership: .external)
        _ = try await runtime.start(columns: 80, rows: 24, pixelSize: nil)
        try await runtime.terminateManagedBlock()
        await runtime.close()
        #expect(try await owner.blocks(in: first.sessionID).contains { $0.id == first.blockID })
        try await owner.destroy(first.sessionID)
        try await owner.destroy(other.sessionID)
        await owner.close()
    }

    private func readMarker(_ stream: TerminalOutputStream) async throws {
        try await SSHClient.runWithDeadline(.seconds(5)) {
            var output = Data()
            for await bytes in stream {
                output.append(bytes)
                if output.range(of: Data("rex-visible".utf8)) != nil { return }
            }
            throw SSHError.notConnected
        }
    }
}

extension RexFlowIntegrationTests {
    private struct HostVerifier: SSHHostKeyVerifying {
        let fingerprint: String
        func verify(_ candidate: SSHHostKeyCandidate) -> SSHHostKeyVerificationDecision {
            candidate.fingerprint == fingerprint ? .trusted : .approvalRequired
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VVTERM_REX_SSH_PORT"] != nil))
    func forwardedControlAndTerminalUseSeparateSSHChannels() async throws {
        let environment = ProcessInfo.processInfo.environment
        let path = try #require(environment["SWIFT_REX_TEST_SOCKET"])
        let port = try #require(environment["VVTERM_REX_SSH_PORT"].flatMap(Int.init))
        let username = try #require(environment["VVTERM_REX_SSH_USERNAME"])
        let fingerprint = try #require(environment["VVTERM_REX_SSH_FINGERPRINT"])
        let key = try #require(environment["VVTERM_REX_SSH_KEY_PATH"])
        let credentials = ServerCredentials(serverId: UUID(), privateKey: try Data(contentsOf: URL(fileURLWithPath: key)))
        let config = SSHSessionConfig(
            host: "127.0.0.1", port: port, username: username, connectionMode: .standard,
            authMethod: .sshKey, credentials: credentials
        )
        let session = SSHSession(config: config, hostKeyVerifier: HostVerifier(fingerprint: fingerprint))
        try await session.connect()
        do {
            let endpoint = Endpoint(tunnel: { try await session.openRexChannel(path: path) })
            let control = try await RexEndpoint.connect(endpoint)
            let runtime = try await RexRemoteSessionBackend.create(using: control, directory: nil, retryKey: UUID())
            let shell = try await runtime.start(columns: 80, rows: 24, pixelSize: nil)
            try await runtime.write(Data("printf 'rex-%s\\n' visible\n".utf8))
            try await readMarker(shell.stream)
            try await runtime.resize(columns: 96, rows: 28, pixelSize: nil)
            #expect(await runtime.probe())
            try await runtime.terminateManagedBlock()
            let block = try RexTerminalRuntime.block(for: runtime.attachment.identifier)
            #expect(try await !control.sessions().contains { $0.id == block.sessionID })
            await runtime.close()
            await session.disconnect()
        } catch {
            await session.disconnect()
            throw error
        }
    }
}
