import SwiftUI

struct SessionListSection<ServerMenu: View>: View {
    let servers: [Server]
    let tabManager: TerminalTabManager
    @ObservedObject var fileTabs: RemoteFileTabManager
    @ObservedObject var fileBrowser: RemoteFileBrowserStore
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
    @AppStorage("serverGroupOrder") private var groupOrder = ServerGroupOrder()
    @State private var request: TabRequest?

    private enum TabRequest: Equatable {
        case select(SessionDestination)
        case create(UUID)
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

    private var actions: SessionListActions {
        SessionListActions(tabManager: tabManager, fileTabs: fileTabs, fileBrowser: fileBrowser)
    }

    private func isLocked(_ server: Server) -> Bool {
        unlockedServerIDs?.contains(server.id) == false
    }

    private var sections: some DynamicViewContent {
        let order = onConnect == nil ? ServerGroupOrder() : groupOrder
        return ForEach(order.ordered(servers)) { server in
            let entries = entries(for: server)
            if onConnect != nil || !entries.isEmpty {
                serverSection(server: server, entries: entries)
            }
        }
    }

    private func entries(for server: Server) -> [SessionListEntry] {
        isLocked(server) ? [] : SessionListEntry.entries(
            server: server, tabManager: tabManager, fileTabs: fileTabs, fileBrowser: fileBrowser
        )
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
        #elseif os(macOS) && compiler(>=6.4)
        if #available(macOS 27, *), onConnect != nil {
            LazyVStack(spacing: 4) { sections.reorderable() }
                .reorderContainer(for: Server.self) { change in
                    switch change.destination.position {
                    case .before(let target): saveOrder(moving: change.sources, before: target)
                    case .end: saveOrder(moving: change.sources, before: nil)
                    }
                }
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
            ForEach(groupOrder.ordered(servers)) { server in
                serverSection(server: server, entries: entries(for: server))
                    .draggable(ServerGroupDrag(serverID: server.id))
                    .dropDestination(for: ServerGroupDrag.self) { items, _ in
                        guard let source = items.first?.serverID else { return false }
                        return moveServer(source, to: server.id)
                    }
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
                groupHeading(server, expanded: expanded, hasTabs: !tabs.isEmpty)
                    .foregroundStyle(.secondary)
            } row: { entry in
                sessionRow(entry, inset: true)
            } action: {
                tabAction(server: server, entries: tabs)
            }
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
            case .create(let id):
                guard let server = servers.first(where: { $0.id == id }), !isLocked(server) else { return }
                guard canConnect(to: server) else { presentation = .tabLimit; return }
                // openTab checks the server lock before creating a tab.
                guard let tab = try? await tabManager.openTab(for: server), !Task.isCancelled,
                      actions.select(.terminal(serverID: id, tabID: tab.id)) else { return }
                #if os(macOS)
                collapsed.remove(id)
                #endif
                onOpen(server)
            }
        }
        .limitReachedAlert(.tabs, isPresented: Binding(
            get: { if case .tabLimit = presentation { true } else { false } },
            set: { if !$0, case .tabLimit = presentation { presentation = nil } }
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
            case .server: Text("All terminal and file tabs for this server will be closed.")
            }
        }
    }

    @ViewBuilder
    private func serverSection(server: Server, entries: [SessionListEntry]) -> some View {
        let expanded = expansion(for: server)
        #if os(iOS)
        if #available(iOS 17.0, *) {
            Section(isExpanded: expanded) {
                groupRows(server: server, entries: entries)
            } header: {
                if onConnect != nil {
                    groupHeading(server, expanded: expanded, hasTabs: !entries.isEmpty)
                } else {
                    serverLabel(server).contextMenu { disconnectButton(server) }
                }
            }
        } else {
            Section {
                if expanded.wrappedValue { groupRows(server: server, entries: entries) }
            } header: {
                if onConnect != nil {
                    manualGroupHeading(server, expanded: expanded, hasTabs: !entries.isEmpty)
                } else {
                    Button {
                        withAnimation { expanded.wrappedValue.toggle() }
                    } label: {
                        HStack {
                            serverLabel(server).contextMenu { disconnectButton(server) }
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
            VStack(alignment: .leading, spacing: 0) {
                ServerGroupHeading(server: server, expanded: expanded,
                                   addTab: entries.isEmpty ? nil : { request = .create(server.id) }) {
                    serverMenu(server)
                    if !entries.isEmpty { disconnectButton(server) }
                }
                ServerGroupDisclosureLayout(progress: expanded.wrappedValue ? 1 : 0) {
                    VStack(alignment: .leading, spacing: 2) {
                        groupRows(server: server, entries: entries)
                    }
                    .padding(.top, 2)
                }
                .clipped()
                .disabled(!expanded.wrappedValue)
                .allowsHitTesting(expanded.wrappedValue)
                .accessibilityHidden(!expanded.wrappedValue)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .contentShape(.dragPreview, Rectangle())
        }
        #endif
    }

    @ViewBuilder
    private func groupRows(server: Server, entries: [SessionListEntry]) -> some View {
        ForEach(entries) { sessionRow($0) }
        tabAction(server: server, entries: entries)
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
                    Button { request = .create(server.id) } label: {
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
            && !fileTabs.tabsByServer.contains { $0.key != server.id && !$0.value.isEmpty }
    }

    #if os(iOS)
    private func serverLabel(_ server: Server) -> some View {
        Label {
            Text(server.name)
                .lineLimit(1)
                .truncationMode(.tail)
        } icon: {
            ServerIconView(server: server, size: sectionIconSize)
        }
        .textCase(nil)
        .accessibilityIdentifier("vvterm.sessions.server.\(server.id)")
    }

    private func groupHeading(_ server: Server, expanded: Binding<Bool>, hasTabs: Bool) -> some View {
        HStack(spacing: 2) {
            let title = serverLabel(server)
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

    private func manualGroupHeading(_ server: Server, expanded: Binding<Bool>, hasTabs: Bool) -> some View {
        HStack(spacing: 2) {
            groupHeading(server, expanded: expanded, hasTabs: hasTabs)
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

    #if compiler(>=6.4)
    private func saveOrder(moving sources: [UUID], before: UUID?) {
        var order = groupOrder
        if order.move(sources, before: before, visible: servers, all: serverManager.servers) {
            groupOrder = order
        }
    }
    #endif

    private func moveServer(_ source: UUID, to target: UUID) -> Bool {
        var order = groupOrder
        guard order.move(source, to: target, visible: servers, all: serverManager.servers) else { return false }
        withAnimation { groupOrder = order }
        return true
    }

    private func disconnectButton(_ server: Server) -> some View {
        Button(role: .destructive) { presentation = .removal(.server(server.id)) } label: {
            Label("Disconnect Server", systemImage: "power")
        }
    }

    @ViewBuilder
    private func sessionRow(_ entry: SessionListEntry, inset: Bool = false) -> some View {
        let selected = isSelected(entry)
        let button = Button { request = .select(entry.id) } label: {
            SessionListRow(entry: entry, isSelected: selected)
                .padding(.horizontal, inset ? 16 : 0)
                .padding(.vertical, inset ? 10 : 0)
                .frame(minHeight: inset ? SessionListRow.groupedMinimumHeight : nil)
                #if os(macOS)
                .padding(.leading, 8)
                .frame(minHeight: 32)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("vvterm.sessions.tab.\(entry.id.tabID)")
        .accessibilityAddTraits(selected ? .isSelected : [])

        #if os(macOS)
        SidebarSessionRow(selected: selected, close: { presentation = .removal(.tab(entry.id)) }) {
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
        }
    }

    private func remove(_ removal: Removal) {
        switch removal {
        case .tab(let destination): actions.close(destination)
        case .server(let id):
            actions.disconnect(serverID: id)
        }
    }
}
