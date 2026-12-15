import SwiftUI

extension SessionListSection {
    @ViewBuilder
    func serverSection(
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
                    tabButtons: isLocked(server) ? [] : viewTabConfig.configuration.sidebarButtons(for: server.connectionMode),
                    hasStatsTab: statsTabs.hasOpenTab(for: server.id),
                    onOpenStats: {
                        if let tab = statsTabs.tab(for: server.id) {
                            select(.stats(serverID: server.id, tabID: tab.id))
                        } else {
                            request = .open(server.id, .stats)
                        }
                    },
                    onNewFiles: { request = .open(server.id, .files) },
                    onNewTerminal: { request = .open(server.id, .terminal) },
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
        let destinations = entries.map(\.id)
        VStack(alignment: .leading, spacing: SessionTabLiveReorderPolicy.rowSpacing) {
            ForEach(entries) { entry in
                let isDragged = activeTabDrag?.serverID == server.id
                    && activeTabDrag?.tabID == entry.id.tabID
                let offsetY = isDragged ? (activeTabDrag?.visualOffsetY ?? 0) : 0
                sessionRow(entry, server: server, isDragging: isDragged, destinations: destinations)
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
        .animation(liveReorderAnimation, value: destinations)
        tabAction(server: server, entries: entries)
        #else
        ForEach(entries) { entry in
            sessionRow(entry, server: server)
        }
        tabAction(server: server, entries: entries)
        #endif
    }

    @ViewBuilder
    func tabAction(server: Server, entries: [SessionListEntry]) -> some View {
        if let onConnect {
            let locked = isLocked(server)
            Group {
                if entries.isEmpty {
                    Button {
                        onConnect(server)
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
                if !entries.isEmpty && viewTabConfig.configuration.forConnection(server.connectionMode).visibleTabs.contains(.terminal) {
                    Button { request = .open(server.id, .terminal) } label: {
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

    #if os(macOS)
    @ViewBuilder
    private func newTabMenuItems(for server: Server) -> some View {
        Button {
            request = .open(server.id, .terminal)
        } label: {
            Label("New Terminal", systemImage: "terminal")
        }

        if server.connectionMode.supportsSSHServices {
            Button {
                request = .open(server.id, .files)
            } label: {
                Label("New Files", systemImage: "folder")
            }

            Button {
                request = .open(server.id, .stats)
            } label: {
                Label(
                    statsTabs.hasOpenTab(for: server.id) ? "Show Activity Monitor" : "Open Activity Monitor",
                    systemImage: "chart.bar.xaxis"
                )
            }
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

    func groupHeading(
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
}
