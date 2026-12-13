import Foundation
import Combine
import Testing
@testable import VVTerm

extension TerminalTabManagerLifecycleTests {
    @Suite(.serialized)
    @MainActor
    struct Tmux: TerminalTabManagerTestSupport {
        @Test
        func managedTmuxEndClosesItsLastPaneAndTab() async {
            await withCleanManager { manager in
                let tab = TerminalTab(serverId: UUID(), title: "Managed tmux")
                installTab(tab, in: manager, connectionState: .connected)
                manager.remoteSessionCoordinator.setAttachment(
                    for: tab.rootPaneId,
                    identifier: remoteSessionIdentifier("vvterm_test"),
                    ownership: .managed
                )
                manager.remoteSessionCoordinator.updateStatus(.foreground, for: tab.rootPaneId)
    
                manager.handleShellEnd(for: tab.rootPaneId, reason: .remoteSessionTerminated(.managed))
    
                #expect(manager.sessionState.tabs(for: tab.serverId).isEmpty)
                #expect(manager.sessionState.paneState(for: tab.rootPaneId) == nil)
                #expect(manager.remoteSessionCoordinator.attachment(for: tab.rootPaneId) == nil)
            }
        }
    
        @Test
        func managedTmuxEndClosesOnlyItsPaneInSplitTab() async {
            await withCleanManager { manager in
                let secondPaneId = UUID()
                var tab = TerminalTab(serverId: UUID(), title: "Split tmux")
                tab.layout = .split(.init(
                    direction: .horizontal,
                    ratio: 0.5,
                    left: .leaf(paneId: tab.rootPaneId),
                    right: .leaf(paneId: secondPaneId)
                ))
                installTab(tab, in: manager, connectionState: .connected)
                manager.sessionState.setPaneState(TerminalPaneState(
                    paneId: secondPaneId,
                    tabId: tab.id,
                    serverId: tab.serverId
                ))
                manager.remoteSessionCoordinator.setAttachment(
                    for: secondPaneId,
                    identifier: remoteSessionIdentifier("vvterm_second"),
                    ownership: .managed
                )
                manager.remoteSessionCoordinator.updateStatus(.background, for: secondPaneId)
    
                manager.handleShellEnd(for: secondPaneId, reason: .remoteSessionTerminated(.managed))
    
                let remainingTab = manager.sessionState.tabs(for: tab.serverId).first
                #expect(remainingTab?.allPaneIds == [tab.rootPaneId])
                #expect(manager.sessionState.paneState(for: tab.rootPaneId) != nil)
                #expect(manager.sessionState.paneState(for: secondPaneId) == nil)
            }
        }
    
        @Test
        func managedTmuxDetachPreservesPaneAndSuppressesAutomaticReconnect() async {
            await withCleanManager { manager in
                let tab = TerminalTab(serverId: UUID(), title: "Detached tmux")
                installTab(tab, in: manager, connectionState: .connected)
                manager.remoteSessionCoordinator.setAttachment(
                    for: tab.rootPaneId,
                    identifier: remoteSessionIdentifier("vvterm_test"),
                    ownership: .managed
                )
                manager.remoteSessionCoordinator.updateStatus(.foreground, for: tab.rootPaneId)
    
                manager.handleShellEnd(for: tab.rootPaneId, reason: .remoteSessionDetached(.managed))
    
                #expect(manager.sessionState.tabs(for: tab.serverId) == [tab])
                #expect(manager.sessionState.paneState(for: tab.rootPaneId)?.connectionState == .disconnected)
                #expect(manager.sessionState.paneState(for: tab.rootPaneId)?.disconnectReason == .remoteSessionDetached)
                #expect(manager.sessionState.paneState(for: tab.rootPaneId)?.disconnectReason?.allowsAutomaticReconnect == false)
                #expect(manager.remoteSessionCoordinator.attachment(for: tab.rootPaneId)?.attachment.identifier.rawValue == "vvterm_test")
                #expect(
                    manager.remoteSessionCoordinator.attachment(for: tab.rootPaneId)?
                        .managedSessionConfirmed == true
                )
            }
        }
    
        @Test
        func disconnectedTmuxProbePreservesConfirmedAttachmentInsteadOfReportingMissing() async {
            await withTmuxEnabled {
                await withCleanManager { manager in
                    let tab = TerminalTab(serverId: UUID(), title: "Long-idle tmux reconnect")
                    installTab(tab, in: manager, connectionState: .disconnected)
                    manager.remoteSessionCoordinator.setAttachment(
                        for: tab.rootPaneId,
                        identifier: remoteSessionIdentifier("vvterm_existing"),
                        ownership: .managed,
                        managedSessionConfirmed: true
                    )
                    manager.remoteSessionCoordinator.updateStatus(.background, for: tab.rootPaneId)
    
                    let disconnectedClient = SSHClient.testing()
                    guard let startToken = manager.transportCoordinator.beginShellStart(
                        for: tab.rootPaneId,
                        client: disconnectedClient
                    ) else {
                        Issue.record("Expected disconnected shell start")
                        return
                    }
    
                    do {
                        _ = try await manager.remoteSessionCoordinator.startupPlan(
                            for: tab.rootPaneId,
                            serverID: tab.serverId,
                            client: disconnectedClient,
                            startToken: startToken,
                            availabilityResolver: {
                                .indeterminate(.disconnected)
                            }
                        )
                        Issue.record("An indeterminate tmux probe should retry the connection")
                    } catch {
                        #expect(error is SSHError)
                    }
    
                    #expect(manager.sessionState.paneState(for: tab.rootPaneId)?.remoteSessionStatus == .background)
                    #expect(manager.remoteSessionCoordinator.attachment(for: tab.rootPaneId) == TerminalRemoteSessionAttachmentState(
                        identifier: remoteSessionIdentifier("vvterm_existing"),
                        ownership: .managed,
                        managedSessionConfirmed: true
                    ))
                    #expect(manager.remoteSessionCoordinator.attachPrompt == nil)
    
                    manager.transportCoordinator.finishShellStart(
                        for: tab.rootPaneId,
                        client: disconnectedClient,
                        startToken: startToken
                    )
                }
            }
        }
    
        @Test
        func explicitMissingTmuxProbeClearsAttachmentAndReportsMissing() async {
            await withTmuxEnabled {
                await withCleanManager { manager in
                    let tab = TerminalTab(serverId: UUID(), title: "Confirmed missing tmux")
                    installTab(tab, in: manager, connectionState: .disconnected)
                    manager.remoteSessionCoordinator.setAttachment(
                        for: tab.rootPaneId,
                        identifier: remoteSessionIdentifier("vvterm_existing"),
                        ownership: .managed,
                        managedSessionConfirmed: true
                    )
                    manager.remoteSessionCoordinator.updateStatus(.background, for: tab.rootPaneId)
    
                    let client = SSHClient.testing()
                    guard let startToken = manager.transportCoordinator.beginShellStart(
                        for: tab.rootPaneId,
                        client: client
                    ) else {
                        Issue.record("Expected shell start")
                        return
                    }
                    _ = try? await manager.remoteSessionCoordinator.startupPlan(
                        for: tab.rootPaneId,
                        serverID: tab.serverId,
                        client: client,
                        startToken: startToken,
                        availabilityResolver: { .confirmedMissing }
                    )
    
                    #expect(manager.sessionState.paneState(for: tab.rootPaneId)?.remoteSessionStatus == .missing)
                    #expect(manager.remoteSessionCoordinator.attachment(for: tab.rootPaneId) == nil)
    
                    manager.transportCoordinator.finishShellStart(
                        for: tab.rootPaneId,
                        client: client,
                        startToken: startToken
                    )
                }
            }
        }
    
        @Test
        func unsupportedVersionProbeNeverReportsMissing() async {
            await withTmuxEnabled {
                await withCleanManager { manager in
                    let tab = TerminalTab(serverId: UUID(), title: "Confirmed missing tmux")
                    installTab(tab, in: manager, connectionState: .disconnected)
                    manager.remoteSessionCoordinator.setAttachment(
                        for: tab.rootPaneId,
                        identifier: remoteSessionIdentifier("vvterm_existing"),
                        ownership: .managed,
                        managedSessionConfirmed: true
                    )
                    manager.remoteSessionCoordinator.updateStatus(.background, for: tab.rootPaneId)

                    let client = SSHClient.testing()
                    guard let startToken = manager.transportCoordinator.beginShellStart(
                        for: tab.rootPaneId,
                        client: client
                    ) else {
                        Issue.record("Expected shell start")
                        return
                    }
                    let plan = try? await manager.remoteSessionCoordinator.startupPlan(
                        for: tab.rootPaneId,
                        serverID: tab.serverId,
                        client: client,
                        startToken: startToken,
                        availabilityResolver: {
                            .incompatible(RemoteSessionProbe(
                                backendIdentifier: .tmux,
                                executable: try! RemoteSessionExecutable(validating: "/usr/bin/tmux"),
                                implementationVariant: "unsupported",
                                rawVersion: "tmux 99.0",
                                semanticVersion: RemoteSessionSemanticVersion("99.0"),
                                shellFamily: .posix,
                                shellExecutable: "/bin/sh"
                            ))
                        }
                    )

                    #expect(manager.sessionState.paneState(for: tab.rootPaneId)?.remoteSessionStatus == .unsupportedVersion("tmux 99.0"))
                    #expect(plan != nil)
                    #expect(plan?.command == nil)
                    #expect(manager.remoteSessionCoordinator.shouldApplyWorkingDirectory(for: tab.rootPaneId))
                    #expect(manager.remoteSessionCoordinator.attachment(for: tab.rootPaneId) == nil)

                    manager.transportCoordinator.finishShellStart(
                        for: tab.rootPaneId,
                        client: client,
                        startToken: startToken
                    )
                }
            }
        }

        @Test
        func staleMissingTmuxProbeCannotOverwriteReplacementOwner() async {
            await withTmuxEnabled {
                await withCleanManager { manager in
                    let tab = TerminalTab(serverId: UUID(), title: "Stale tmux probe")
                    installTab(tab, in: manager, connectionState: .disconnected)
                    manager.remoteSessionCoordinator.setAttachment(
                        for: tab.rootPaneId,
                        identifier: remoteSessionIdentifier("vvterm_existing"),
                        ownership: .managed,
                        managedSessionConfirmed: true
                    )
                    manager.remoteSessionCoordinator.updateStatus(.background, for: tab.rootPaneId)
    
                    let client = SSHClient.testing()
                    let gate = TmuxAvailabilityGate()
                    guard let staleStartToken = manager.transportCoordinator.beginShellStart(
                        for: tab.rootPaneId,
                        client: client
                    ) else {
                        Issue.record("Expected stale shell start")
                        return
                    }
    
                    let stalePlan = Task { @MainActor in
                        do {
                            _ = try await manager.remoteSessionCoordinator.startupPlan(
                                for: tab.rootPaneId,
                                serverID: tab.serverId,
                                client: client,
                                startToken: staleStartToken,
                                availabilityResolver: { await gate.waitForResolution() }
                            )
                            return false
                        } catch is CancellationError {
                            return true
                        } catch {
                            Issue.record("Unexpected stale probe error: \(error)")
                            return false
                        }
                    }
    
                    #expect(await gate.waitUntilBlocked())
                    manager.transportCoordinator.finishShellStart(
                        for: tab.rootPaneId,
                        client: client,
                        startToken: staleStartToken
                    )
                    guard let replacementStartToken = manager.transportCoordinator.beginShellStart(
                        for: tab.rootPaneId,
                        client: client
                    ) else {
                        Issue.record("Expected replacement shell start")
                        return
                    }
                    await gate.resolve(.confirmedMissing)
    
                    #expect(await stalePlan.value)
                    #expect(manager.sessionState.paneState(for: tab.rootPaneId)?.remoteSessionStatus == .background)
                    #expect(manager.remoteSessionCoordinator.attachment(for: tab.rootPaneId) == TerminalRemoteSessionAttachmentState(
                        identifier: remoteSessionIdentifier("vvterm_existing"),
                        ownership: .managed,
                        managedSessionConfirmed: true
                    ))
    
                    manager.transportCoordinator.finishShellStart(
                        for: tab.rootPaneId,
                        client: client,
                        startToken: replacementStartToken
                    )
                }
            }
        }
    }
}
