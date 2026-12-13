import SwiftUI

extension SessionListSection {
    #if os(iOS) && compiler(>=6.4)
    func saveOrder(moving sources: [UUID], before: UUID?) {
        var order = groupOrder
        if order.move(sources, before: before, visible: servers, all: serverManager.servers) {
            groupOrder = order
        }
    }
    #endif

    #if os(iOS)
    func moveServer(_ source: UUID, to target: UUID) -> Bool {
        var order = groupOrder
        guard order.move(source, to: target, visible: servers, all: serverManager.servers) else { return false }
        withAnimation { groupOrder = order }
        return true
    }
    #endif

    #if os(macOS)
    func recordSectionHeight(_ height: CGFloat, for serverID: UUID) {
        guard height.isFinite, height > 0 else { return }
        if abs((measuredSectionHeights[serverID] ?? 0) - height) > 0.5 {
            measuredSectionHeights[serverID] = height
        }
    }

    func serverReorderGesture(for server: Server) -> some Gesture {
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

    func tabReorderGesture(
        for entry: SessionListEntry,
        server: Server,
        coordinateSpace: String
    ) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(coordinateSpace))
            .onChanged { gesture in
                let ids = actions.orderedDestinations(for: server, order: tabOrder).map(\.tabID)
                guard ids.count > 1, let currentIndex = ids.firstIndex(of: entry.id.tabID) else {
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
                    count: ids.count
                )

                if resolved.targetIndex != currentIndex {
                    var order = tabOrder
                    let targetTabID = ids[resolved.targetIndex]
                    if order.move(entry.id.tabID, to: targetTabID, orderedIDs: ids, for: server.id) {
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

    func disconnectButton(_ server: Server) -> some View {
        Button(role: .destructive) { presentation = .removal(.server(server.id)) } label: {
            Label("Disconnect Server", systemImage: "power")
        }
    }

    func didOpen(_ server: Server) {
        #if os(macOS)
        if collapsed.contains(server.id) { collapsed.remove(server.id) }
        guard selectedServerID != server.id else { return }
        #endif
        onOpen(server)
    }

    func select(_ destination: SessionDestination) {
        #if os(macOS)
        guard let current = serverManager.stateStore.server(withID: destination.serverID),
              !isLocked(current),
              !serverManager.isServerLocked(current, hasProAccess: storeManager.allowsProFeatures) else { return }
        // Keep prompts and replacement of in-flight requests on the cancellable task path.
        if request == nil, !(appLock.fullAppLockEnabled && appLock.isAppLocked),
           appLock.canAccessServerWithoutPrompt(current) {
            if actions.select(destination) { didOpen(current) }
            return
        }
        #endif
        request = .select(destination)
    }

    @ViewBuilder
    func sessionRow(
        _ entry: SessionListEntry,
        server: Server? = nil,
        inset: Bool = false,
        isDragging: Bool = false,
        destinations: [SessionDestination] = []
    ) -> some View {
        let selected = isSelected(entry)
        let button = Button { select(entry.id) } label: {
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
        .contextMenu { tabActions(for: entry, in: destinations) }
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
    private func tabActions(for entry: SessionListEntry, in ordered: [SessionDestination] = []) -> some View {
        #if os(macOS)
        if case .files(let id, let tab) = entry.id {
            Button("Duplicate Tab") { request = .duplicateFile(id, tab) }
            ForEach(SessionTabOrder.FileGroup.allCases, id: \.self) { group in
                let targets = SessionTabOrder.fileTabs(group, relativeTo: entry.id, in: ordered)
                Button(group.title, role: .destructive) {
                    presentation = .removal(.files(group, targets))
                }
                .disabled(targets.isEmpty)
            }
            Divider()
        }
        #endif
        Button { presentation = .details(entry) } label: { Label("Details", systemImage: "info.circle") }
        Button(role: .destructive) { presentation = .removal(.tab(entry.id)) } label: {
            Label("Close Tab", systemImage: "xmark")
        }
    }

    var removalTitle: String {
        switch presentation?.removal {
        #if os(macOS)
        case .files(let group, _): group.title
        #endif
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

    func remove(_ removal: Removal) {
        switch removal {
        case .tab(let destination):
            actions.close(destination)
            #if os(macOS)
            pruneTabOrder(for: destination.serverID)
            #endif
        #if os(macOS)
        case .files(_, let targets):
            for target in targets { actions.close(target) }
            if let first = targets.first { pruneTabOrder(for: first.serverID) }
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
struct ConditionalClipModifier: ViewModifier {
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
