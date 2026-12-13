#if os(iOS) && DEBUG
import Combine
import SwiftUI
import UIKit

extension TerminalReconnectUITestHarness {
    func prepareFixture() async {
        guard case .preparing = fixtureState else { return }

        if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-widget-route") {
            let server = Server(id: Self.serverId, workspaceId: Self.workspaceId, name: "Widget fixture",
                                host: Self.sshHost, port: 1, username: "fixture")
            await serverManager.loadData()
            await tabManager.resetForTesting()
            serverManager.stateStore.replaceCollections(
                servers: [server], workspaces: [Workspace(id: Self.workspaceId, name: "Widgets")]
            )
            fixtureState = .ready(server)
            return
        }

        if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-rex-route") {
            let server = Server(
                id: Self.serverId, workspaceId: Self.workspaceId, name: "Rex",
                host: "rex.example", port: 443, username: "", connectionMode: .rex
            )
            await serverManager.loadData()
            await tabManager.resetForTesting()
            serverManager.stateStore.replaceCollections(servers: [server], workspaces: serverManager.stateStore.workspaces)
            tabManager.sessionState.selectView(.stats, for: server.id)
            fixtureState = .ready(server)
            return
        }

        do {
            let username = try fixtureUsername()
            let privateKey = try fixturePrivateKey()
            let sshPort = usesETRecoveryHarness ? Self.fixtureDefaults.integer(forKey: "etSSHPort") : Self.sshPort
            let etPort = usesETRecoveryHarness ? Self.fixtureDefaults.integer(forKey: "etPort") : 2022
            let startupCommand = usesETRecoveryHarness
                ? Self.fixtureDefaults.string(forKey: "etRecoveryStartupCommand") : nil
            if usesETRecoveryHarness {
                guard (1...65_535).contains(sshPort), (1...65_535).contains(etPort), startupCommand?.isEmpty == false else {
                    throw FixtureError.missingETConfiguration
                }
            }
            // Finish startup loading before installing the fixture collection.
            // Otherwise that load can remove its server after the route mounts.
            await serverManager.loadData()
            let server = Server(
                id: Self.serverId,
                workspaceId: Self.workspaceId,
                environment: .development,
                name: "DEV-199 Loopback",
                host: Self.sshHost,
                port: sshPort,
                eternalTerminalPort: etPort,
                username: username,
                connectionMode: usesETRecoveryHarness ? .eternalTerminal : .standard,
                authMethod: .sshKey,
                remoteSessionEnabledOverride: false,
                remoteShellStartupCommand: startupCommand
            )

            if !usesColdRelaunchHarness || seedsColdRelaunchHarness {
                await tabManager.resetForTesting()
            }
            KnownHostsManager.shared.remove(host: Self.sshHost, port: sshPort)
            if let fingerprint = Self.fixtureDefaults.string(forKey: "sshHostFingerprint") {
                KnownHostsManager.shared.save(entry: .init(
                    host: Self.sshHost,
                    port: sshPort,
                    fingerprint: fingerprint,
                    keyType: Self.fixtureDefaults.integer(forKey: "sshHostKeyType"),
                    addedAt: Date(),
                    lastSeenAt: Date()
                ))
            }
            if !usesColdRelaunchHarness || seedsColdRelaunchHarness {
                try KeychainManager.shared.deleteCredentials(for: server.id)
            }
            var credentials = ServerCredentials(serverId: server.id)
            credentials.privateKey = privateKey
            try KeychainManager.shared.storeCredentials(credentials, for: server)
            if usesNavigationHarness {
                fileTabs.disconnect(serverId: server.id)
                serverManager.stateStore.replaceCollections(
                    servers: navigationFixtureServers(activeServer: server),
                    workspaces: [
                        Workspace(
                            id: Self.workspaceId,
                            name: "DEV-213 Navigation"
                        )
                    ]
                )
            } else {
                serverManager.stateStore.replaceCollections(
                    servers: [server],
                    workspaces: serverManager.stateStore.workspaces
                )
            }

            if (!usesColdRelaunchHarness || seedsColdRelaunchHarness) && !startsWithUnopenedServer {
                let firstTab = try await tabManager.openTab(for: server)
                if usesTabSwitchHarness {
                    _ = try await tabManager.openTab(for: server)
                    tabManager.sessionState.selectTab(firstTab.id, for: server.id)
                } else if usesColdRelaunchHarness {
                    guard tabManager.splitHorizontal(
                        tab: firstTab,
                        paneId: firstTab.rootPaneId,
                        hasProAccess: true
                    ) != nil else {
                        throw VVTermError.connectionFailed("Unable to seed split layout")
                    }
                    let secondTab = try await tabManager.openTab(for: server)
                    tabManager.sessionState.selectTab(secondTab.id, for: server.id)
                } else {
                    tabManager.sessionState.selectTab(firstTab.id, for: server.id)
                }
            } else if usesColdRelaunchHarness, tabManager.sessionState.tabs(for: server.id).isEmpty {
                throw VVTermError.connectionFailed("Cold relaunch snapshot was not restored")
            }
            if usesSessionsHarness {
                _ = fileTabs.openTab(for: server, seedPath: "/tmp", hasProAccess: true)
            }
            tabManager.sessionState.selectView(.terminal, for: server.id)
            if startsWithUnopenedServer {
                viewTabConfiguration.setDefaultTab(.terminal)
            }
            fixtureState = .ready(server)
        } catch {
            fixtureState = .failed(error.localizedDescription)
        }
    }

    private func fixtureUsername() throws -> String {
        guard let username = Self.fixtureDefaults.string(forKey: Self.fixtureUsernameDefaultsKey),
              !username.isEmpty else { throw FixtureError.missingUsername }
        return username
    }

    private func fixturePrivateKey() throws -> Data {
        guard let encoded = Self.fixtureDefaults.string(forKey: Self.fixturePrivateKeyDefaultsKey),
              let data = Data(base64Encoded: encoded),
              !data.isEmpty else {
            throw FixtureError.invalidPrivateKey
        }
        return data
    }

    func navigationFixtureServers(activeServer: Server) -> [Server] {
        if usesSessionsHarness { return [activeServer] }
        let fillerServers = (1...24).map { index in
            Server(
                workspaceId: Self.workspaceId,
                environment: .development,
                name: String(format: "Navigation Server %02d", index),
                host: "192.0.2.\(index)",
                username: "vvterm",
                authMethod: .password,
                remoteSessionEnabledOverride: false
            )
        }
        return fillerServers + [activeServer]
    }
}
#endif
