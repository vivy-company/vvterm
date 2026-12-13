import Foundation
import Combine
import Testing
@testable import VVTerm

extension TerminalSessionStateStoreTests {
    @Test
    func serverSnapshotPublisherIgnoresOtherServersAndWorkingDirectoryChurn() {
        let selections = ConnectionViewSelectionStore()
        let store = makeStore(
            snapshot: StateStoreSnapshotMemory(),
            selections: selections
        )
        let observedServerId = UUID()
        let otherServerId = UUID()
        var updateCount = 0
        let cancellation = store.changes(for: observedServerId).dropFirst().sink { _ in
            updateCount += 1
        }
        defer { cancellation.cancel() }

        let otherTab = TerminalTab(serverId: otherServerId, title: "Other")
        store.install(
            otherTab,
            paneState: TerminalPaneState(
                paneId: otherTab.rootPaneId,
                tabId: otherTab.id,
                serverId: otherServerId
            ),
            select: true
        )
        selections.setSelection(.files, for: otherServerId)

        #expect(updateCount == 0)

        let observedTab = TerminalTab(serverId: observedServerId, title: "Observed")
        store.install(
            observedTab,
            paneState: TerminalPaneState(
                paneId: observedTab.rootPaneId,
                tabId: observedTab.id,
                serverId: observedServerId
            ),
            select: true
        )

        #expect(updateCount > 0)
        let relevantUpdateCount = updateCount

        store.updatePane(otherTab.rootPaneId) { state in
            state.connectionState = .connected
        }
        store.updatePane(observedTab.rootPaneId) { state in
            state.workingDirectory = "/tmp/output-driven-update"
        }
        selections.setSelection(.stats, for: otherServerId)

        #expect(updateCount == relevantUpdateCount)

        store.updatePane(observedTab.rootPaneId) { state in
            state.connectionState = .connected
        }

        #expect(updateCount == relevantUpdateCount + 1)
    }

    @Test
    func noOpPaneMutationDoesNotPublish() {
        let store = makeStore(
            snapshot: StateStoreSnapshotMemory(),
            selections: ConnectionViewSelectionStore()
        )
        let tab = TerminalTab(serverId: UUID(), title: "Stable")
        let pane = TerminalPaneState(
            paneId: tab.rootPaneId,
            tabId: tab.id,
            serverId: tab.serverId
        )
        store.install(tab, paneState: pane, select: true)
        var updateCount = 0
        let cancellation = store.objectWillChange.sink {
            updateCount += 1
        }
        defer { cancellation.cancel() }

        let didChange = store.updatePane(tab.rootPaneId) { state in
            state.workingDirectory = state.workingDirectory
        }
        store.setPaneState(pane)

        #expect(didChange == false)
        #expect(updateCount == 0)
    }

    @Test
    func legacyTmuxStateMigratesOnceAndNextWriteUsesCurrentSchema() throws {
        let sourceSnapshot = StateStoreSnapshotMemory()
        let sourceResolver = makeResolver()
        let source = TerminalSessionStateStore(
            snapshotStore: sourceSnapshot,
            connectionViewSelections: ConnectionViewSelectionStore(),
            remoteSessionResolver: sourceResolver
        )
        let tab = TerminalTab(serverId: UUID(), title: "Migrated")
        source.install(
            tab,
            paneState: TerminalPaneState(
                paneId: tab.rootPaneId,
                tabId: tab.id,
                serverId: tab.serverId
            ),
            select: true
        )
        let attachment = RemoteSessionAttachment(
            identifier: try RemoteSessionIdentifier(
                backendIdentifier: .tmux,
                validating: "legacy-session"
            ),
            ownership: .managed
        )
        sourceResolver.setAttachment(
            TerminalRemoteSessionAttachmentState(
                attachment: attachment,
                managedSessionConfirmed: true
            ),
            for: tab.rootPaneId
        )
        let envelope = try RemoteSessionLifecycleEnvelope(
            token: "legacy-marker",
            operationID: #require(UUID(
                uuidString: "11111111-2222-3333-4444-555555555555"
            ))
        )
        source.updatePane(tab.rootPaneId, persist: true) {
            $0.remoteSessionResumeContext = RemoteSessionLifecycleContext(
                attachment: attachment,
                envelope: envelope,
                presenceProbe: RemoteSessionPresenceProbe(
                    command: "probe",
                    existsMarker: "exists",
                    missingMarker: "missing"
                )
            )
        }
        let currentData = try source.snapshotDataForTesting()
        var root = try #require(
            JSONSerialization.jsonObject(with: currentData) as? [String: Any]
        )
        var servers = try #require(root["servers"] as? [[String: Any]])
        var tabs = try #require(servers[0]["tabs"] as? [[String: Any]])
        let currentAttachments = try #require(
            tabs[0].removeValue(forKey: "remoteSessionAttachments") as? [Any]
        )
        var legacyAttachments = currentAttachments
        for index in stride(from: 1, to: legacyAttachments.count, by: 2) {
            let state = try #require(legacyAttachments[index] as? [String: Any])
            let attachment = try #require(state["attachment"] as? [String: Any])
            let identifier = try #require(attachment["identifier"] as? [String: Any])
            legacyAttachments[index] = [
                "sessionName": try #require(identifier["rawValue"] as? String),
                "ownership": try #require(attachment["ownership"] as? String),
                "managedSessionConfirmed": state["managedSessionConfirmed"] as? Bool ?? false
            ]
        }
        tabs[0]["tmuxAttachments"] = legacyAttachments
        let currentContexts = try #require(
            tabs[0].removeValue(forKey: "remoteSessionResumeContexts") as? [Any]
        )
        var legacyContexts = currentContexts
        for index in stride(from: 1, to: legacyContexts.count, by: 2) {
            let context = try #require(legacyContexts[index] as? [String: Any])
            let contextAttachment = try #require(context["attachment"] as? [String: Any])
            let contextEnvelope = try #require(context["envelope"] as? [String: Any])
            legacyContexts[index] = [
                "ownership": try #require(contextAttachment["ownership"] as? String),
                "markerToken": try #require(contextEnvelope["token"] as? String)
            ]
        }
        tabs[0]["eternalTerminalTmuxResumeContexts"] = legacyContexts
        servers[0]["tabs"] = tabs
        root["servers"] = servers
        root.removeValue(forKey: "version")

        let migratedSnapshot = StateStoreSnapshotMemory(
            data: try JSONSerialization.data(withJSONObject: root)
        )
        let migratedResolver = makeResolver()
        let migrated = TerminalSessionStateStore(
            snapshotStore: migratedSnapshot,
            connectionViewSelections: ConnectionViewSelectionStore(),
            remoteSessionResolver: migratedResolver
        )

        let state = try #require(migratedResolver.attachment(for: tab.rootPaneId))
        #expect(state.attachment.identifier.backendIdentifier == .tmux)
        #expect(state.attachment.identifier.rawValue == "legacy-session")
        #expect(state.attachment.ownership == .managed)
        #expect(state.managedSessionConfirmed)
        let lifecycle = try #require(
            migrated.paneState(for: tab.rootPaneId)?.remoteSessionResumeContext
        )
        #expect(lifecycle.attachment == attachment)
        #expect(lifecycle.observation == .legacyTmux(markerToken: "legacy-marker"))

        migrated.persistNow()
        let rewritten = try #require(migratedSnapshot.data)
        let rewrittenText = String(decoding: rewritten, as: UTF8.self)
        #expect(rewrittenText.contains("\"version\":3"))
        #expect(rewrittenText.contains("remoteSessionAttachments"))
        #expect(rewrittenText.contains("legacyTmuxMarkerToken"))
        #expect(!rewrittenText.contains("eternalTerminalTmuxResumeContexts"))
        #expect(!rewrittenText.contains("tmuxAttachments"))
    }

    func makeStore(
        snapshot: StateStoreSnapshotMemory,
        selections: ConnectionViewSelectionStore
    ) -> TerminalSessionStateStore {
        return TerminalSessionStateStore(
            snapshotStore: snapshot,
            connectionViewSelections: selections,
            remoteSessionResolver: makeResolver()
        )
    }

    private func makeResolver() -> RemoteSessionAttachResolver {
        RemoteSessionAttachResolver(
            configuration: .testing,
            remoteSessions: UnavailableTerminalRemoteSessionService()
        )
    }
}
