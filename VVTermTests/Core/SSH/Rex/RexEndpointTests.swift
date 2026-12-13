import Foundation
import CloudKit
import RexCore
import Testing
@testable import VVTerm

struct RexEndpointTests {
    @Test func browserPrefersScriptAndForegroundNamesWithoutPaths() {
        #expect(RexRemoteSessionBackend.programName(from: [
            "foreground": ["script": "/tmp/tool.js", "argv0": "node", "name": "node"]
        ]) == "tool.js")
        #expect(RexRemoteSessionBackend.programName(from: [
            "foreground": ["argv0": "/usr/bin/vim", "name": "vim.basic"], "child": ["name": "zsh"]
        ]) == "vim")
        #expect(RexRemoteSessionBackend.programName(from: [
            "foreground": .null, "child": ["argv0": "-zsh"]
        ]) == "zsh")
        #expect(RexRemoteSessionBackend.programName(from: nil) == nil)
    }

    @Test func onlyAbsoluteUnixSocketsAreForwarded() throws {
        #expect(try RexEndpoint.socketPath(status: #"{"endpoint":"unix:///tmp/rex.sock"}"#) == "/tmp/rex.sock")
        for endpoint in ["tcp://localhost:22", "unix://host/socket", "unix:///tmp/\\u0000", "unix:///" + String(repeating: "a", count: 110)] {
            #expect(throws: RexConnectionError.self) {
                try RexEndpoint.socketPath(status: "{\"endpoint\":\"\(endpoint)\"}")
            }
        }
        #expect(RexEndpoint.statusCommand.contains("--autostart=false"))
        let dial = RexEndpoint.dialCommand(path: "/tmp/Rex Server/cli.sock")
        #expect(dial.contains("--server '/tmp/Rex Server/cli.sock' __internal dial-stdio"))
        #expect(dial.contains("--autostart=false"))
    }

    @Test func pastedUnixURLUsesTheDecodedSocketPath() throws {
        let endpoint = "unix:///tmp/Application%20Support/rex/server.sock"
        let path = "/tmp/Application Support/rex/server.sock"
        var form = ServerFormModel(defaultRemoteSessionEnabled: false,
                                   defaultRemoteSessionBackendIdentifier: .tmux,
                                   defaultRemoteSessionStartupBehavior: .ask)
        form.changeTransport(to: .rex)
        form.rexAddress = endpoint
        #expect(form.isValid)
        #expect(!form.shouldDetectSystemForIcon)
        let server = form.makeServer(id: UUID(), workspaceID: UUID(), createdAt: Date())
        #expect(server.connectionMode == .rex)
        #expect(server.host == path)
        #expect(server.displayAddress == path)
        #expect(try RexEndpoint.socketPath(status: "{\"endpoint\":\"\(endpoint)\"}") == path)
        #expect(RexAddress("unix:///tmp/a%2520b") == .socket("/tmp/a%20b"))
        #expect(RexAddress("/tmp/a%20b") == .socket("/tmp/a%20b"))
        #expect(RexAddress("unix:///" + String(repeating: "%41", count: 102)) != nil)
        for invalid in ["unix://host/path", "unix:///", "unix:////tmp/a", "unix:///tmp/a%00b",
                        "unix:///tmp/a%0Ab", "unix:///tmp/a%zz", "unix:///tmp/a?query", "unix:///tmp/a#fragment",
                        "unix:///" + String(repeating: "%41", count: 103)] {
            #expect(RexAddress(invalid) == nil)
        }
    }

    @Test func directRexDoesNotUseSSHSecrets() throws {
        var form = ServerFormModel(defaultRemoteSessionEnabled: false,
                                   defaultRemoteSessionBackendIdentifier: .tmux,
                                   defaultRemoteSessionStartupBehavior: .plainShell)
        form.name = "Test"
        form.host = "server.example"
        form.username = "test"
        form.authMethod = .sshKey
        form.sshKey = "unused"
        form.changeTransport(to: .rex)
        #expect(form.rexAddress == "https://server.example")
        #expect(form.isValid)
        let server = form.makeServer(id: UUID(), workspaceID: UUID(), createdAt: Date())
        #expect(server.username.isEmpty)
        #expect(server.remoteSessionEnabledOverride == true)
        #expect(server.remoteSessionBackendIdentifier == .rex)
        #expect(server.remoteSessionStartupBehaviorOverride == .ask)
        #expect(ServerConnectionTestPlan(server: server) == .rex)
        #expect(form.makeCredentials(serverID: server.id).sshKey == nil)
        let restored = try JSONDecoder().decode(Server.self, from: JSONEncoder().encode(server))
        #expect(restored.connectionMode == .rex)
        #expect(restored.remoteSessionBackendIdentifier == .rex)
        form.changeTransport(to: .standard)
        #expect(form.port == "22")
        #expect(form.effectiveBackend == .tmux)
        form.remoteSessionEnabled = true
        form.remoteSessionBackendIdentifier = .rex
        #expect(form.isValid)
        form.changeTransport(to: .mosh)
        #expect(!form.isValid)
    }

    @Test func rexAddressesRoundTripThroughSavedServersAndCloudRecords() throws {
        var form = ServerFormModel(defaultRemoteSessionEnabled: false,
                                   defaultRemoteSessionBackendIdentifier: .tmux,
                                   defaultRemoteSessionStartupBehavior: .ask)
        form.remoteSessionStartupBehavior = .createManaged
        form.remoteShellStartupAction.command = "echo example"
        form.changeTransport(to: .rex)
        #expect(!form.isValid)
        for value in ["https://host", "https://host:8443", "/tmp/rex.sock", "ssh://me@host", "ssh://me@host:2222"] {
            form.rexAddress = value
            form.password = ""
            if value.hasPrefix("ssh:") {
                #expect(!form.isValid)
                form.password = "test"
                #expect(form.effectiveMode == .rexSSH)
                #expect(form.effectiveUsername == "me")
            }
            #expect(form.isValid)
            let server = form.makeServer(id: UUID(), workspaceID: UUID(), createdAt: Date())
            let record = ServerCloudKitRecordCodec.record(for: server, in: CKRecordZone.default().zoneID, now: Date())
            let saved = try #require(ServerCloudKitRecordCodec.server(from: record, now: Date()))
            #expect(saved.displayAddress == value)
            #expect(saved.remoteSessionStartupBehaviorOverride == .ask)
            #expect(saved.remoteShellStartupAction == nil)
            #expect(saved.name == (value.hasPrefix("/") ? "rex.sock" : "host"))
            #expect(ServerTransportSelection(server: saved) == .rex)
        }
        for invalid in ["http://host", "https://user@host", "ssh://me:password@host", "https://host:99999",
                        "https://host:99999999999999999999999999999999999", "https://host/foo", "https://host?token=123", "ssh://host", "ssh://user@host:0", "//bad"] {
            #expect(RexAddress(invalid) == nil)
        }
    }
}
