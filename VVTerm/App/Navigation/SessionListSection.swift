import SwiftUI

struct SessionListSection<ServerMenu: View>: View {
    let servers: [Server]
    let tabManager: TerminalTabManager
    @ObservedObject var fileTabs: RemoteFileTabManager
    @ObservedObject var fileBrowser: RemoteFileBrowserStore
    #if os(macOS)
    @ObservedObject var statsTabs: StatsTabManager
    let statsRuntimeStore: ServerStatsRuntimeStore
    #endif
    let selectedServerID: UUID?
    let onOpen: (Server) -> Void
    let onConnect: ((Server) -> Void)?
    let unlockedServerIDs: Set<UUID>?
    let serverMenu: (Server) -> ServerMenu
    @ObservedObject var sessionState: TerminalSessionStateStore
    @ObservedObject private var titles: TerminalPaneTitleStore
    @ObservedObject var viewSelections: ConnectionViewSelectionStore
    @EnvironmentObject var appLock: AppLockManager
    @EnvironmentObject var storeManager: StoreManager
    @State var collapsed: Set<UUID> = []
    @EnvironmentObject var serverManager: ServerManager
    #if os(iOS)
    @Environment(\.locale) private var locale
    @Environment(\.privacyModeEnabled) private var privacyModeEnabled
    #endif
    @AppStorage("serverGroupOrder") var groupOrder = ServerGroupOrder()
    #if os(macOS)
    @AppStorage(SessionTabOrder.defaultsKey) var tabOrder = SessionTabOrder()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var activeTabDrag: ActiveTabDrag?
    @State var activeServerDrag: ActiveServerDrag?
    @State var measuredSectionHeights: [UUID: CGFloat] = [:]

    struct ActiveTabDrag: Equatable {
        let serverID: UUID
        let tabID: UUID
        let grabOffsetInRow: CGFloat
        var visualOffsetY: CGFloat
    }

    struct ActiveServerDrag: Equatable {
        let serverID: UUID
        let grabOffsetInSection: CGFloat
        var visualOffsetY: CGFloat
    }

    static var serverGroupsCoordinateSpace: String { "vvterm.serverGroups" }
    var liveReorderAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86)
    }
    #endif
    @State var request: SessionListActions.Request?
    @EnvironmentObject var viewTabConfig: ViewTabConfigurationManager
    @State var presentation: Presentation?
    #if os(iOS)
    @ScaledMetric(relativeTo: .subheadline) var sectionIconSize = 16
    static var headingHeight: CGFloat { 36 }
    #endif

    enum Presentation {
        case details(SessionListEntry)
        case removal(Removal)
        case tabLimit
        case fileTabLimit

        var details: SessionListEntry? {
            guard case .details(let entry) = self else { return nil }
            return entry
        }

        var removal: Removal? {
            guard case .removal(let removal) = self else { return nil }
            return removal
        }
    }

    enum Removal {
        case tab(SessionDestination)
        #if os(macOS)
        case files(SessionTabOrder.FileGroup, [SessionDestination])
        #endif
        case server(UUID)
    }

    #if os(macOS)
    init(servers: [Server], tabManager: TerminalTabManager,
         fileTabs: RemoteFileTabManager, fileBrowser: RemoteFileBrowserStore,
         statsTabs: StatsTabManager, statsRuntimeStore: ServerStatsRuntimeStore,
         selectedServerID: UUID? = nil,
         onConnect: ((Server) -> Void)? = nil,
         unlockedServerIDs: Set<UUID>? = nil,
         @ViewBuilder serverMenu: @escaping (Server) -> ServerMenu = { _ in EmptyView() },
         onOpen: @escaping (Server) -> Void) {
        self.servers = servers
        self.tabManager = tabManager
        self.fileTabs = fileTabs
        self.fileBrowser = fileBrowser
        self.statsTabs = statsTabs
        self.statsRuntimeStore = statsRuntimeStore
        self.selectedServerID = selectedServerID
        self.onOpen = onOpen
        self.onConnect = onConnect
        self.unlockedServerIDs = unlockedServerIDs
        self.serverMenu = serverMenu
        _sessionState = ObservedObject(wrappedValue: tabManager.sessionState)
        _titles = ObservedObject(wrappedValue: tabManager.titleStore)
        _viewSelections = ObservedObject(wrappedValue: tabManager.connectionViewSelections)
    }
    #else
    init(servers: [Server], tabManager: TerminalTabManager,
         fileTabs: RemoteFileTabManager, fileBrowser: RemoteFileBrowserStore,
         selectedServerID: UUID? = nil,
         onConnect: ((Server) -> Void)? = nil,
         unlockedServerIDs: Set<UUID>? = nil,
         @ViewBuilder serverMenu: @escaping (Server) -> ServerMenu = { _ in EmptyView() },
         onOpen: @escaping (Server) -> Void) {
        self.servers = servers
        self.tabManager = tabManager
        self.fileTabs = fileTabs
        self.fileBrowser = fileBrowser
        self.selectedServerID = selectedServerID
        self.onOpen = onOpen
        self.onConnect = onConnect
        self.unlockedServerIDs = unlockedServerIDs
        self.serverMenu = serverMenu
        _sessionState = ObservedObject(wrappedValue: tabManager.sessionState)
        _titles = ObservedObject(wrappedValue: tabManager.titleStore)
        _viewSelections = ObservedObject(wrappedValue: tabManager.connectionViewSelections)
    }
    #endif

    var actions: SessionListActions {
        #if os(macOS)
        SessionListActions(
            tabManager: tabManager,
            fileTabs: fileTabs,
            fileBrowser: fileBrowser,
            statsTabs: statsTabs,
            statsRuntimeStore: statsRuntimeStore
        )
        #else
        SessionListActions(tabManager: tabManager, fileTabs: fileTabs, fileBrowser: fileBrowser)
        #endif
    }

    func isLocked(_ server: Server) -> Bool {
        unlockedServerIDs?.contains(server.id) == false
    }

    #if os(iOS)
    private var sections: some DynamicViewContent {
        let order = onConnect == nil ? ServerGroupOrder() : groupOrder
        return ForEach(order.ordered(servers)) { server in
            let entries = entries(for: server)
            if onConnect != nil || !entries.isEmpty {
                serverSection(server: server, entries: entries)
            }
        }
    }
    #endif

    func entries(for server: Server) -> [SessionListEntry] {
        guard !isLocked(server) else { return [] }
        #if os(macOS)
        return SessionListEntry.entries(
            server: server,
            tabManager: tabManager,
            fileTabs: fileTabs,
            fileBrowser: fileBrowser,
            statsTabs: statsTabs,
            order: tabOrder
        )
        #else
        return SessionListEntry.entries(
            server: server, tabManager: tabManager, fileTabs: fileTabs, fileBrowser: fileBrowser
        )
        #endif
    }

    func expansion(for server: Server) -> Binding<Bool> {
        Binding(
            get: { !collapsed.contains(server.id) },
            set: { if $0 { collapsed.remove(server.id) } else { collapsed.insert(server.id) } }
        )
    }

    @ViewBuilder
    private var sectionList: some View {
        #if os(iOS) && compiler(>=6.4)
        if #available(iOS 27, *), onConnect != nil {
            reorderableGroups
        } else {
            standardSections
        }
        #else
        standardSections
        #endif
    }

    @ViewBuilder
    private var standardSections: some View {
        #if os(iOS)
        if onConnect != nil {
            List { sections }
        } else {
            sections
        }
        #else
        if onConnect != nil {
            let orderedServers = groupOrder.ordered(servers)
            VStack(alignment: .leading, spacing: ServerGroupLiveReorderPolicy.sectionSpacing) {
                ForEach(orderedServers) { server in
                    let isDragged = activeServerDrag?.serverID == server.id
                    let offsetY = isDragged ? (activeServerDrag?.visualOffsetY ?? 0) : 0
                    serverSection(
                        server: server,
                        entries: entries(for: server),
                        canReorderServer: orderedServers.count > 1,
                        isDraggingServer: isDragged
                    )
                    .background {
                        GeometryReader { proxy in
                            Color.clear
                                .onAppear {
                                    recordSectionHeight(proxy.size.height, for: server.id)
                                }
                                .onChange(of: proxy.size.height) { newHeight in
                                    recordSectionHeight(newHeight, for: server.id)
                                }
                        }
                    }
                    .offset(y: offsetY)
                    .zIndex(isDragged ? 20 : (activeTabDrag?.serverID == server.id ? 5 : 0))
                }
            }
            .modifier(SidebarTabHoverTracking(isDragging: activeTabDrag != nil || activeServerDrag != nil))
            .coordinateSpace(name: Self.serverGroupsCoordinateSpace)
            .animation(liveReorderAnimation, value: orderedServers.map(\.id))
            .onDisappear {
                activeServerDrag = nil
                activeTabDrag = nil
            }
        }
        #endif
    }

    #if os(iOS) && compiler(>=6.4)
    @available(iOS 27, *)
    private var reorderableGroups: some View {
        let ordered = groupOrder.ordered(servers)
        return ServerGroupList(servers: ordered) { source, before in
            saveOrder(moving: [source], before: before)
        } content: { server in
            let tabs = entries(for: server)
            let expanded = expansion(for: server)
            ReorderableServerGroup(entries: tabs, expanded: expanded) {
                groupHeading(
                    server,
                    expanded: expanded,
                    hasTabs: !tabs.isEmpty,
                    statusIndicator: SessionListEntry.serverStatusIndicator(for: tabs)
                )
                    .foregroundStyle(.secondary)
            } row: { entry in
                sessionRow(entry, inset: true)
            } action: {
                tabAction(server: server, entries: tabs)
            }
            .environmentObject(storeManager)
            .environmentObject(appLock)
            .environmentObject(serverManager)
            .environment(\.locale, locale)
            .environment(\.privacyModeEnabled, privacyModeEnabled)
        }
        .ignoresSafeArea(.container, edges: .bottom)
    }
    #endif

    #if os(iOS)
    var usesNativeReordering: Bool {
        #if compiler(>=6.4)
        if #available(iOS 27, macOS 27, *) { return true }
        #endif
        return false
    }
    #endif

    var body: some View {
        sectionList
        .task(id: request) {
            guard let request else { return }
            defer { if self.request == request { self.request = nil } }
            guard let server = servers.first(where: { $0.id == request.serverID }), !isLocked(server) else { return }
            do {
                guard try await actions.perform(
                    request, for: server, appLock: appLock, store: storeManager, servers: serverManager
                ), !Task.isCancelled else { return }
                didOpen(server)
            } catch SessionListActions.OpenError.fileTabLimit {
                presentation = .fileTabLimit
            } catch SessionListActions.OpenError.tabLimit {
                presentation = .tabLimit
            } catch {
                // Unlock cancelled or another request owns this server.
            }
        }
        .limitReachedAlert(.tabs, isPresented: Binding(
            get: { if case .tabLimit = presentation { true } else { false } },
            set: { if !$0, case .tabLimit = presentation { presentation = nil } }
        ))
        .limitReachedAlert(.fileTabs, isPresented: Binding(
            get: { if case .fileTabLimit = presentation { true } else { false } },
            set: { if !$0, case .fileTabLimit = presentation { presentation = nil } }
        ))
        .sheet(item: Binding(
            get: { presentation?.details },
            set: { presentation = $0.map(Presentation.details) }
        )) { entry in
            NavigationStack { SessionDetailsView(entry: entry) }
        }
        .alert(removalTitle, isPresented: Binding(
            get: { presentation?.removal != nil },
            set: { if !$0 { presentation = nil } }
        ), presenting: presentation?.removal) { removal in
            Button(removalTitle, role: .destructive) { remove(removal) }
                .accessibilityIdentifier("vvterm.sessions.confirmRemoval")
            Button("Cancel", role: .cancel) {}
        } message: { removal in
            switch removal {
            #if os(macOS)
            case .files: Text("Only the selected file tabs will be closed.")
            #endif
            case .tab: Text("This closes only this tab. Other tabs remain open.")
            case .server:
                #if os(macOS)
                Text("All open tabs for this server will be closed.")
                #else
                Text("All terminal and file tabs for this server will be closed.")
                #endif
            }
        }
    }
}
