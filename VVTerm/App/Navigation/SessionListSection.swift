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
    @ObservedObject private var sessionState: TerminalSessionStateStore
    @ObservedObject private var titles: TerminalPaneTitleStore
    @ObservedObject private var viewSelections: ConnectionViewSelectionStore
    @EnvironmentObject private var appLock: AppLockManager
    @EnvironmentObject private var storeManager: StoreManager
    @State private var collapsed: Set<UUID> = []
    @EnvironmentObject private var serverManager: ServerManager
    #if os(iOS)
    @Environment(\.locale) private var locale
    @Environment(\.privacyModeEnabled) private var privacyModeEnabled
    #endif
    @AppStorage("serverGroupOrder") private var groupOrder = ServerGroupOrder()
    #if os(macOS)
    @AppStorage(SessionTabOrder.defaultsKey) private var tabOrder = SessionTabOrder()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeTabDrag: ActiveTabDrag?
    @State private var activeServerDrag: ActiveServerDrag?
    @State private var measuredSectionHeights: [UUID: CGFloat] = [:]

    private struct ActiveTabDrag: Equatable {
        let serverID: UUID
        let tabID: UUID
        let grabOffsetInRow: CGFloat
        var visualOffsetY: CGFloat
    }

    private struct ActiveServerDrag: Equatable {
        let serverID: UUID
        let grabOffsetInSection: CGFloat
        var visualOffsetY: CGFloat
    }

    private static var serverGroupsCoordinateSpace: String { "vvterm.serverGroups" }
    private var liveReorderAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86)
    }
    #endif
    @State private var request: TabRequest?

    private enum TabRequest: Equatable {
        case select(SessionDestination)
        case createTerminal(UUID)
        #if os(macOS)
        case createFiles(UUID)
        case openStats(UUID)
        #endif
    }

    @State private var presentation: Presentation?
    #if os(iOS)
    @ScaledMetric(relativeTo: .subheadline) private var sectionIconSize = 16
    private static var headingHeight: CGFloat { 36 }
    #endif

    private enum Presentation {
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

    private enum Removal {
        case tab(SessionDestination)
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

    private var actions: SessionListActions {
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

    private func isLocked(_ server: Server) -> Bool {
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

    private func entries(for server: Server) -> [SessionListEntry] {
        guard !isLocked(server) else { return [] }
        #if os(macOS)
        let raw = SessionListEntry.entries(
            server: server,
            tabManager: tabManager,
            fileTabs: fileTabs,
            fileBrowser: fileBrowser,
            statsTabs: statsTabs
        )
        return tabOrder.ordered(raw, for: server.id)
        #else
        return SessionListEntry.entries(
            server: server, tabManager: tabManager, fileTabs: fileTabs, fileBrowser: fileBrowser
        )
        #endif
    }

    private func expansion(for server: Server) -> Binding<Bool> {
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
    private var usesNativeReordering: Bool {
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
            switch request {
            case .select(let destination):
                guard let server = servers.first(where: { $0.id == destination.serverID }),
                      !isLocked(server), await appLock.ensureServerUnlocked(server), !Task.isCancelled,
                      actions.select(destination) else { return }
                onOpen(server)
            case .createTerminal(let id):
                guard let server = servers.first(where: { $0.id == id }), !isLocked(server) else { return }
                guard canConnect(to: server) else { presentation = .tabLimit; return }
                // openTab checks the server lock before creating a tab.
                guard let tab = try? await tabManager.openTab(for: server), !Task.isCancelled,
                      actions.select(.terminal(serverID: id, tabID: tab.id)) else { return }
                #if os(macOS)
                collapsed.remove(id)
                #endif
                onOpen(server)
            #if os(macOS)
            case .createFiles(let id):
                guard let server = servers.first(where: { $0.id == id }), !isLocked(server) else { return }
                guard canOpenAnotherSurface(on: server) else { presentation = .tabLimit; return }
                guard fileTabs.canOpenNewTab(for: server.id, hasProAccess: storeManager.allowsProFeatures) else {
                    presentation = .fileTabLimit
                    return
                }
                guard await appLock.ensureServerUnlocked(server), !Task.isCancelled else { return }
                let seedPath = sessionState.selectedTab(for: server.id).flatMap {
                    sessionState.paneState(for: $0.focusedPaneId)?.workingDirectory
                }
                guard let fileTab = fileTabs.openTab(
                    for: server,
                    seedPath: seedPath,
                    hasProAccess: storeManager.allowsProFeatures
                ) else {
                    presentation = .fileTabLimit
                    return
                }
                fileBrowser.prepareNewTab(fileTab, duplicating: nil)
                guard actions.select(.files(serverID: id, tabID: fileTab.id)) else { return }
                collapsed.remove(id)
                onOpen(server)
            case .openStats(let id):
                guard let server = servers.first(where: { $0.id == id }), !isLocked(server) else { return }
                guard statsTabs.hasOpenTab(for: id) || canOpenAnotherSurface(on: server) else {
                    presentation = .tabLimit
                    return
                }
                guard await appLock.ensureServerUnlocked(server), !Task.isCancelled else { return }
                let statsTab = statsTabs.openTab(for: id)
                guard actions.select(.stats(serverID: id, tabID: statsTab.id)) else { return }
                collapsed.remove(id)
                onOpen(server)
            #endif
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

    @ViewBuilder
    private func serverSection(
        server: Server,
        entries: [SessionListEntry],
        canReorderServer: Bool = false,
        isDraggingServer: Bool = false
    ) -> some View {
        let expanded = expansion(for: server)
        #if os(iOS)
        let statusIndicator = SessionListEntry.serverStatusIndicator(for: entries)
        if #available(iOS 17.0, *) {
            Section(isExpanded: expanded) {
                groupRows(server: server, entries: entries)
            } header: {
                if onConnect != nil {
                    groupHeading(
                        server,
                        expanded: expanded,
                        hasTabs: !entries.isEmpty,
                        statusIndicator: statusIndicator
                    )
                } else {
                    serverLabel(server, statusIndicator: statusIndicator)
                        .contextMenu { disconnectButton(server) }
                }
            }
        } else {
            Section {
                if expanded.wrappedValue { groupRows(server: server, entries: entries) }
            } header: {
                if onConnect != nil {
                    manualGroupHeading(
                        server,
                        expanded: expanded,
                        hasTabs: !entries.isEmpty,
                        statusIndicator: statusIndicator
                    )
                } else {
                    Button {
                        withAnimation { expanded.wrappedValue.toggle() }
                    } label: {
                        HStack {
                            serverLabel(server, statusIndicator: statusIndicator)
                                .contextMenu { disconnectButton(server) }
                            Spacer()
                            Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        #else
        if onConnect != nil {
            let isDraggingTabInServer = activeTabDrag?.serverID == server.id
            VStack(alignment: .leading, spacing: 0) {
                ServerGroupHeading(
                    server: server,
                    expanded: expanded,
                    statusIndicator: SessionListEntry.serverStatusIndicator(for: entries),
                    showsTabButtons: !isLocked(server),
                    hasStatsTab: statsTabs.hasOpenTab(for: server.id),
                    onOpenStats: { request = .openStats(server.id) },
                    onNewFiles: { request = .createFiles(server.id) },
                    onNewTerminal: { request = .createTerminal(server.id) },
                    options: {
                        if !isLocked(server) {
                            newTabMenuItems(for: server)
                            Divider()
                        }
                        serverMenu(server)
                        if !entries.isEmpty { disconnectButton(server) }
                    }
                )
                .highPriorityGesture(
                    serverReorderGesture(for: server),
                    including: canReorderServer ? .all : .subviews
                )

                ServerGroupDisclosureLayout(progress: expanded.wrappedValue ? 1 : 0) {
                    VStack(alignment: .leading, spacing: 2) {
                        groupRows(server: server, entries: entries)
                    }
                    .padding(.top, 2)
                }
                .modifier(ConditionalClipModifier(isClipped: !isDraggingTabInServer && !isDraggingServer))
                .disabled(!expanded.wrappedValue)
                .allowsHitTesting(expanded.wrappedValue && !isDraggingServer)
                .accessibilityHidden(!expanded.wrappedValue)
            }
            .padding(.vertical, 4)
            .background {
                if isDraggingServer {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.sidebarHoverFill.opacity(0.65))
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if isDraggingServer {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(isDraggingServer ? 1.015 : 1.0)
            .shadow(
                color: .black.opacity(isDraggingServer ? 0.22 : 0),
                radius: isDraggingServer ? 10 : 0,
                y: isDraggingServer ? 4 : 0
            )
            .contextMenu {
                if !isLocked(server) {
                    newTabMenuItems(for: server)
                    Divider()
                }
                serverMenu(server)
                if !entries.isEmpty { disconnectButton(server) }
            }
        }
        #endif
    }

    @ViewBuilder
    private func groupRows(server: Server, entries: [SessionListEntry]) -> some View {
        #if os(macOS)
        let coordinateSpace = "vvterm.tabGroup.\(server.id.uuidString)"
        VStack(alignment: .leading, spacing: SessionTabLiveReorderPolicy.rowSpacing) {
            ForEach(entries) { entry in
                let isDragged = activeTabDrag?.serverID == server.id
                    && activeTabDrag?.tabID == entry.id.tabID
                let offsetY = isDragged ? (activeTabDrag?.visualOffsetY ?? 0) : 0
                sessionRow(entry, server: server, isDragging: isDragged)
                    .offset(y: offsetY)
                    .zIndex(isDragged ? 10 : 0)
                    .highPriorityGesture(
                        tabReorderGesture(
                            for: entry,
                            server: server,
                            coordinateSpace: coordinateSpace
                        ),
                        including: entries.count > 1 ? .all : .subviews
                    )
            }
        }
        .coordinateSpace(name: coordinateSpace)
        .animation(liveReorderAnimation, value: entries.map(\.id))
        tabAction(server: server, entries: entries)
        #else
        ForEach(entries) { entry in
            sessionRow(entry, server: server)
        }
        tabAction(server: server, entries: entries)
        #endif
    }

    @ViewBuilder
    private func tabAction(server: Server, entries: [SessionListEntry]) -> some View {
        if let onConnect {
            let locked = isLocked(server)
            Group {
                if entries.isEmpty {
                    Button {
                        if locked || canConnect(to: server) { onConnect(server) }
                        else { presentation = .tabLimit }
                    } label: {
                        Group {
                            if locked {
                                Label("Unlock with Pro", systemImage: "lock")
                            } else {
                                Text("Connect")
                            }
                        }
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        #if os(iOS)
                        .frame(minHeight: 44)
                        #endif
                        .overlay {
                            Capsule().strokeBorder(.secondary.opacity(0.65), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        }
                        .contentShape(Capsule())
                    }
                    .accessibilityIdentifier("vvterm.serverList.connect.\(server.id)")
                }
                #if os(iOS)
                if !entries.isEmpty {
                    Button { request = .createTerminal(server.id) } label: {
                        Text("New Tab")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("vvterm.sessions.addTab.\(server.id)")
                }
                #endif
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            #else
            .foregroundStyle(.secondary)
            #endif
            .frame(maxWidth: .infinity)
            #if os(iOS)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            #endif
            .accessibilityValue(Text(verbatim: server.name))
        }
    }

    private func canConnect(to server: Server) -> Bool {
        if storeManager.allowsProFeatures { return true }
        return sessionState.canOpenNewTab(hasProAccess: false)
            && canOpenAnotherSurface(on: server)
    }

    private func canOpenAnotherSurface(on server: Server) -> Bool {
        if storeManager.allowsProFeatures { return true }
        let otherTerminalOpen = sessionState.serverIdsWithTabs.contains { $0 != server.id }
        let otherFilesOpen = fileTabs.tabsByServer.contains { $0.key != server.id && !$0.value.isEmpty }
        #if os(macOS)
        let otherStatsOpen = statsTabs.serverIdsWithOpenTabs.contains { $0 != server.id }
        return !otherTerminalOpen && !otherFilesOpen && !otherStatsOpen
        #else
        return !otherTerminalOpen && !otherFilesOpen
        #endif
    }

    #if os(macOS)
    @ViewBuilder
    private func newTabMenuItems(for server: Server) -> some View {
        Button {
            request = .createTerminal(server.id)
        } label: {
            Label("New Terminal", systemImage: "terminal")
        }

        Button {
            request = .createFiles(server.id)
        } label: {
            Label("New Files", systemImage: "folder")
        }

        Button {
            request = .openStats(server.id)
        } label: {
            Label(
                statsTabs.hasOpenTab(for: server.id) ? "Show Activity Monitor" : "Open Activity Monitor",
                systemImage: "chart.bar.xaxis"
            )
        }
    }
    #endif

    #if os(iOS)
    private func serverLabel(
        _ server: Server,
        statusIndicator: SessionConnectionStatus.Indicator? = nil
    ) -> some View {
        Label {
            HStack(spacing: 5) {
                Text(server.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let statusIndicator {
                    Circle()
                        .fill(statusIndicator.color)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
            }
        } icon: {
            ServerIconView(server: server, size: sectionIconSize)
        }
        .textCase(nil)
        .accessibilityIdentifier("vvterm.sessions.server.\(server.id)")
    }

    private func groupHeading(
        _ server: Server,
        expanded: Binding<Bool>,
        hasTabs: Bool,
        statusIndicator: SessionConnectionStatus.Indicator?
    ) -> some View {
        HStack(spacing: 2) {
            let title = serverLabel(server, statusIndicator: statusIndicator)
                .frame(maxWidth: .infinity, minHeight: Self.headingHeight, alignment: .leading)
                .contentShape(Rectangle())
            let toggle = { withAnimation { expanded.wrappedValue.toggle() } }
            title.accessibilityHidden(true).overlay {
                if usesNativeReordering {
                    ServerGroupMoveHandle(server: server, toggle: toggle)
                } else {
                    ServerGroupDragHandle(server: server, toggle: toggle) { moveServer($0, to: server.id) }
                }
            }
            Menu {
                serverMenu(server)
                if hasTabs { disconnectButton(server) }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .frame(width: 44, height: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .fixedSize()
            .accessibilityLabel(Text("Server Options"))
            .accessibilityValue(Text(verbatim: server.name))
            .accessibilityIdentifier("vvterm.sessions.options.\(server.id)")
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
    }

    private func manualGroupHeading(
        _ server: Server,
        expanded: Binding<Bool>,
        hasTabs: Bool,
        statusIndicator: SessionConnectionStatus.Indicator?
    ) -> some View {
        HStack(spacing: 2) {
            groupHeading(
                server,
                expanded: expanded,
                hasTabs: hasTabs,
                statusIndicator: statusIndicator
            )
            Button {
                withAnimation { expanded.wrappedValue.toggle() }
            } label: {
                Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.forward")
                    .frame(minWidth: 32, minHeight: Self.headingHeight)
            }
            .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
    }
    #endif

    #if os(iOS) && compiler(>=6.4)
    private func saveOrder(moving sources: [UUID], before: UUID?) {
        var order = groupOrder
        if order.move(sources, before: before, visible: servers, all: serverManager.servers) {
            groupOrder = order
        }
    }
    #endif

    #if os(iOS)
    private func moveServer(_ source: UUID, to target: UUID) -> Bool {
        var order = groupOrder
        guard order.move(source, to: target, visible: servers, all: serverManager.servers) else { return false }
        withAnimation { groupOrder = order }
        return true
    }
    #endif

    #if os(macOS)
    private func recordSectionHeight(_ height: CGFloat, for serverID: UUID) {
        guard height.isFinite, height > 0 else { return }
        if abs((measuredSectionHeights[serverID] ?? 0) - height) > 0.5 {
            measuredSectionHeights[serverID] = height
        }
    }

    private func serverReorderGesture(for server: Server) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.serverGroupsCoordinateSpace))
            .onChanged { gesture in
                let liveServers = groupOrder.ordered(servers)
                guard liveServers.count > 1,
                      let currentIndex = liveServers.firstIndex(where: { $0.id == server.id }) else {
                    return
                }
                let heights = liveServers.map { measuredSectionHeights[$0.id] ?? 64 }
                let origins = ServerGroupLiveReorderPolicy.minYs(heights: heights)

                let grabOffset: CGFloat
                if let existing = activeServerDrag, existing.serverID == server.id {
                    grabOffset = existing.grabOffsetInSection
                } else {
                    grabOffset = gesture.startLocation.y - origins[currentIndex]
                }

                let resolved = ServerGroupLiveReorderPolicy.resolve(
                    pointerY: gesture.location.y,
                    grabOffsetInSection: grabOffset,
                    currentIndex: currentIndex,
                    heights: heights
                )

                if resolved.targetIndex != currentIndex {
                    let targetServerID = liveServers[resolved.targetIndex].id
                    var order = groupOrder
                    if order.move(server.id, to: targetServerID, visible: servers, all: serverManager.servers) {
                        withAnimation(liveReorderAnimation) {
                            groupOrder = order
                        }
                    }
                }

                activeServerDrag = ActiveServerDrag(
                    serverID: server.id,
                    grabOffsetInSection: grabOffset,
                    visualOffsetY: resolved.visualOffsetY
                )
            }
            .onEnded { _ in
                withAnimation(liveReorderAnimation) {
                    activeServerDrag = nil
                }
            }
    }

    private func tabReorderGesture(
        for entry: SessionListEntry,
        server: Server,
        coordinateSpace: String
    ) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(coordinateSpace))
            .onChanged { gesture in
                let liveEntries = entries(for: server)
                guard liveEntries.count > 1,
                      let currentIndex = liveEntries.firstIndex(where: { $0.id.tabID == entry.id.tabID }) else {
                    return
                }

                let grabOffset: CGFloat
                if let existing = activeTabDrag,
                   existing.serverID == server.id,
                   existing.tabID == entry.id.tabID {
                    grabOffset = existing.grabOffsetInRow
                } else {
                    grabOffset = gesture.startLocation.y - CGFloat(currentIndex) * SessionTabLiveReorderPolicy.rowStride
                }

                let resolved = SessionTabLiveReorderPolicy.resolve(
                    pointerY: gesture.location.y,
                    grabOffsetInRow: grabOffset,
                    currentIndex: currentIndex,
                    count: liveEntries.count
                )

                if resolved.targetIndex != currentIndex {
                    var order = tabOrder
                    let targetTabID = liveEntries[resolved.targetIndex].id.tabID
                    if order.move(entry.id.tabID, to: targetTabID, in: liveEntries, for: server.id) {
                        withAnimation(liveReorderAnimation) {
                            tabOrder = order
                        }
                    }
                }

                activeTabDrag = ActiveTabDrag(
                    serverID: server.id,
                    tabID: entry.id.tabID,
                    grabOffsetInRow: grabOffset,
                    visualOffsetY: resolved.visualOffsetY
                )
            }
            .onEnded { _ in
                withAnimation(liveReorderAnimation) {
                    activeTabDrag = nil
                }
            }
    }
    #endif

    private func disconnectButton(_ server: Server) -> some View {
        Button(role: .destructive) { presentation = .removal(.server(server.id)) } label: {
            Label("Disconnect Server", systemImage: "power")
        }
    }

    @ViewBuilder
    private func sessionRow(
        _ entry: SessionListEntry,
        server: Server? = nil,
        inset: Bool = false,
        isDragging: Bool = false
    ) -> some View {
        let selected = isSelected(entry)
        let button = Button { request = .select(entry.id) } label: {
            SessionListRow(entry: entry, isSelected: selected)
                .padding(.horizontal, inset ? 16 : 0)
                .padding(.vertical, inset ? 10 : 0)
                .frame(minHeight: inset ? SessionListRow.groupedMinimumHeight : nil)
                #if os(macOS)
                .padding(.leading, 8)
                .frame(height: SessionTabLiveReorderPolicy.rowHeight)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("vvterm.sessions.tab.\(entry.id.tabID)")
        .accessibilityAddTraits(selected ? .isSelected : [])

        #if os(macOS)
        SidebarSessionRow(
            entry: entry,
            serverName: server?.name ?? "",
            selected: selected,
            isDragging: isDragging,
            close: { presentation = .removal(.tab(entry.id)) }
        ) {
            button
        }
        .contextMenu { tabActions(for: entry) }
        #else
        button
            .contextMenu { tabActions(for: entry) }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                // Only the confirmation deletes the tab. A destructive swipe action
                // makes List remove and restore the row while confirmation is pending.
                Button { presentation = .removal(.tab(entry.id)) } label: {
                    Label("Close Tab", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                }
                .tint(.red)
            }
        #endif
    }

    @ViewBuilder
    private func tabActions(for entry: SessionListEntry) -> some View {
        Button { presentation = .details(entry) } label: { Label("Details", systemImage: "info.circle") }
        Button(role: .destructive) { presentation = .removal(.tab(entry.id)) } label: {
            Label("Close Tab", systemImage: "xmark")
        }
    }

    private var removalTitle: String {
        switch presentation?.removal {
        case .server: String(localized: "Disconnect Server")
        case .tab, nil: String(localized: "Close Tab")
        }
    }

    private func isSelected(_ entry: SessionListEntry) -> Bool {
        guard entry.id.serverID == selectedServerID else { return false }
        guard viewSelections.selection(for: entry.id.serverID) == entry.id.view else { return false }
        switch entry.id {
        case .terminal(let serverID, let tabID): return sessionState.selectedTabId(for: serverID) == tabID
        case .files(let serverID, let tabID): return fileTabs.selectedTab(for: serverID)?.id == tabID
        case .stats(let serverID, let tabID):
            #if os(macOS)
            return statsTabs.tab(for: serverID)?.id == tabID
            #else
            return false
            #endif
        }
    }

    private func remove(_ removal: Removal) {
        switch removal {
        case .tab(let destination):
            actions.close(destination)
            #if os(macOS)
            pruneTabOrder(for: destination.serverID)
            #endif
        case .server(let id):
            actions.disconnect(serverID: id)
            #if os(macOS)
            var order = tabOrder
            order.prune(serverID: id, keeping: [])
            tabOrder = order
            #endif
        }
    }

    #if os(macOS)
    private func pruneTabOrder(for serverID: UUID) {
        var liveIDs = Set(sessionState.tabs(for: serverID).map(\.id))
        liveIDs.formUnion(fileTabs.tabs(for: serverID).map(\.id))
        if let statsTab = statsTabs.tab(for: serverID) {
            liveIDs.insert(statsTab.id)
        }
        var order = tabOrder
        order.prune(serverID: serverID, keeping: liveIDs)
        if order != tabOrder {
            tabOrder = order
        }
    }
    #endif
}

#if os(macOS)
private struct ConditionalClipModifier: ViewModifier {
    let isClipped: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isClipped {
            content.clipped()
        } else {
            content
        }
    }
}
#endif
