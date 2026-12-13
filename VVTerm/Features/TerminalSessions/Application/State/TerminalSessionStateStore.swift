import Combine
import Foundation
import os.log

@MainActor
enum TerminalSessionPaneRemoval {
    case closeTab(TerminalTab)
    case removed(
        paneId: UUID,
        paneState: TerminalPaneState?,
        updatedTab: TerminalTab
    )
}

/// Owns the durable terminal tab graph and its pane state.
@MainActor
final class TerminalSessionStateStore: ObservableObject {
    @Published var tabsByServer: [UUID: [TerminalTab]] = [:] {
        didSet { schedulePersist() }
    }
    @Published var selectedTabByServer: [UUID: UUID] = [:] {
        didSet { schedulePersist() }
    }
    @Published var paneStates: [UUID: TerminalPaneState] = [:]

    let snapshotStore: any TerminalTabSnapshotStoring
    let connectionViewSelections: ConnectionViewSelectionStore
    let remoteSessionResolver: RemoteSessionAttachResolver
    let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "VVTerm",
        category: "TerminalSessionStateStore"
    )
    var persistTask: Task<Void, Never>?
    var isRestoring = false

    init(
        snapshotStore: any TerminalTabSnapshotStoring,
        connectionViewSelections: ConnectionViewSelectionStore,
        remoteSessionResolver: RemoteSessionAttachResolver
    ) {
        self.snapshotStore = snapshotStore
        self.connectionViewSelections = connectionViewSelections
        self.remoteSessionResolver = remoteSessionResolver
        restoreSnapshot()
    }

    var serverIdsWithTabs: Set<UUID> {
        Set(tabsByServer.compactMap { serverId, tabs in
            tabs.isEmpty ? nil : serverId
        })
    }

    var selectedTabChanges: AnyPublisher<[UUID: UUID], Never> {
        $selectedTabByServer
            .eraseToAnyPublisher()
    }

    var paneConnectionStateChanges: AnyPublisher<[ConnectionState], Never> {
        $paneStates
            .map { $0.values.map(\.connectionState) }
            .eraseToAnyPublisher()
    }

    var navigationChanges: AnyPublisher<TerminalSessionNavigationState, Never> {
        Publishers.CombineLatest($tabsByServer, $paneStates)
            .map(Self.makeNavigationState)
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    var navigationState: TerminalSessionNavigationState {
        Self.makeNavigationState(tabsByServer: tabsByServer, paneStates: paneStates)
    }

    private static func makeNavigationState(
        tabsByServer: [UUID: [TerminalTab]],
        paneStates: [UUID: TerminalPaneState]
    ) -> TerminalSessionNavigationState {
        TerminalSessionNavigationState(
            tabCountsByServer: tabsByServer.reduce(into: [:]) { result, element in
                guard !element.value.isEmpty else { return }
                result[element.key] = element.value.count
            },
            connectedServerIds: Set(paneStates.values.compactMap { state in
                state.connectionState.isConnected ? state.serverId : nil
            })
        )
    }

    func changes(for serverId: UUID) -> AnyPublisher<TerminalServerSessionSnapshot, Never> {
        Publishers.CombineLatest3($tabsByServer, $selectedTabByServer, $paneStates)
            .map { tabsByServer, selectedTabByServer, paneStates in
                Self.makeServerSnapshot(
                    serverId: serverId,
                    tabsByServer: tabsByServer,
                    selectedTabByServer: selectedTabByServer,
                    paneStates: paneStates
                )
            }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    func presentationChanges(for paneId: UUID) -> AnyPublisher<TerminalPanePresentationState?, Never> {
        $paneStates
            .map { $0[paneId].map(TerminalPanePresentationState.init) }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    func presentationState(for paneId: UUID) -> TerminalPanePresentationState? {
        paneStates[paneId].map(TerminalPanePresentationState.init)
    }

    func snapshot(for serverId: UUID) -> TerminalServerSessionSnapshot {
        Self.makeServerSnapshot(
            serverId: serverId,
            tabsByServer: tabsByServer,
            selectedTabByServer: selectedTabByServer,
            paneStates: paneStates
        )
    }

    private static func makeServerSnapshot(
        serverId: UUID,
        tabsByServer: [UUID: [TerminalTab]],
        selectedTabByServer: [UUID: UUID],
        paneStates: [UUID: TerminalPaneState]
    ) -> TerminalServerSessionSnapshot {
        TerminalServerSessionSnapshot(
            tabs: tabsByServer[serverId] ?? [],
            selectedTabId: selectedTabByServer[serverId],
            connectionStatesByPane: paneStates.reduce(into: [:]) { result, element in
                guard element.value.serverId == serverId else { return }
                result[element.key] = element.value.connectionState
            }
        )
    }

    var paneIds: Set<UUID> {
        Set(paneStates.keys)
    }

    var allPaneStates: [TerminalPaneState] {
        Array(paneStates.values)
    }

    var connectionStates: [ConnectionState] {
        paneStates.values.map(\.connectionState)
    }

    var hasConnectedPanes: Bool {
        paneStates.values.contains { $0.connectionState.isConnected }
    }

    func tabs(for serverId: UUID) -> [TerminalTab] {
        tabsByServer[serverId] ?? []
    }

    func tab(id tabId: UUID, for serverId: UUID) -> TerminalTab? {
        tabs(for: serverId).first { $0.id == tabId }
    }

    func selectedTabId(for serverId: UUID) -> UUID? {
        selectedTabByServer[serverId]
    }

    func selectedTab(for serverId: UUID) -> TerminalTab? {
        guard let tabId = selectedTabId(for: serverId) else {
            return tabs(for: serverId).first
        }
        return tab(id: tabId, for: serverId)
    }

    func paneState(for paneId: UUID) -> TerminalPaneState? {
        paneStates[paneId]
    }

    func presentationOverrides(for paneId: UUID) -> TerminalPresentationOverrides {
        paneStates[paneId]?.presentationOverrides ?? .empty
    }

    func containsPane(_ paneId: UUID) -> Bool {
        paneStates[paneId] != nil
    }

    func paneStates(for paneIds: [UUID]) -> [TerminalPaneState] {
        paneIds.compactMap { paneStates[$0] }
    }

    func paneStates(forServer serverId: UUID) -> [TerminalPaneState] {
        paneStates.values.filter { $0.serverId == serverId }
    }

    func firstPaneState(for serverId: UUID) -> TerminalPaneState? {
        paneStates.values.first { $0.serverId == serverId }
    }

    @discardableResult
    func createTab(
        serverId: UUID,
        title: String,
        sourcePaneId: UUID?,
        sourceWorkingDirectory: String?,
        remoteSessionStatus: RemoteSessionStatus
    ) -> TerminalTab {
        let tab = TerminalTab(serverId: serverId, title: title)
        var paneState = TerminalPaneState(
            paneId: tab.rootPaneId,
            tabId: tab.id,
            serverId: serverId
        )
        paneState.workingDirectory = sourceWorkingDirectory
        paneState.seedPaneId = sourcePaneId
        paneState.remoteSessionStatus = remoteSessionStatus
        install(tab, paneState: paneState, select: true)
        return tab
    }

    func install(
        _ tab: TerminalTab,
        paneState: TerminalPaneState,
        select: Bool
    ) {
        paneStates[paneState.paneId] = paneState
        var serverTabs = tabsByServer[tab.serverId] ?? []
        if let index = serverTabs.firstIndex(where: { $0.id == tab.id }) {
            serverTabs[index] = tab
        } else {
            serverTabs.append(tab)
        }
        tabsByServer[tab.serverId] = serverTabs
        if select {
            selectedTabByServer[tab.serverId] = tab.id
        }
    }

    func selectTab(_ tabId: UUID?, for serverId: UUID) {
        guard selectedTabByServer[serverId] != tabId else { return }
        if let tabId {
            selectedTabByServer[serverId] = tabId
        } else {
            selectedTabByServer.removeValue(forKey: serverId)
        }
    }

    func selectView(_ selection: ConnectionViewTabID?, for serverId: UUID) {
        guard connectionViewSelections.selection(for: serverId) != selection else { return }
        connectionViewSelections.setSelection(selection, for: serverId)
        schedulePersist()
    }

    @discardableResult
    func removeTab(_ tab: TerminalTab) -> TerminalTab? {
        guard let currentTab = self.tab(id: tab.id, for: tab.serverId),
              var serverTabs = tabsByServer[currentTab.serverId],
              let closingIndex = serverTabs.firstIndex(where: { $0.id == currentTab.id }) else {
            return nil
        }

        for paneId in currentTab.allPaneIds {
            paneStates.removeValue(forKey: paneId)
        }
        serverTabs.remove(at: closingIndex)

        if serverTabs.isEmpty {
            tabsByServer.removeValue(forKey: currentTab.serverId)
            selectedTabByServer.removeValue(forKey: currentTab.serverId)
        } else {
            tabsByServer[currentTab.serverId] = serverTabs
            if selectedTabByServer[currentTab.serverId] == currentTab.id {
                selectedTabByServer[currentTab.serverId] = serverTabs[
                    min(closingIndex, serverTabs.count - 1)
                ].id
            }
        }
        return currentTab
    }

    func removeServer(_ serverId: UUID) {
        for tab in tabs(for: serverId) {
            for paneId in tab.allPaneIds {
                paneStates.removeValue(forKey: paneId)
            }
        }
        tabsByServer.removeValue(forKey: serverId)
        selectedTabByServer.removeValue(forKey: serverId)
    }
}
