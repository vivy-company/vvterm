#if os(macOS)
import SwiftUI

nonisolated struct MacTerminalPaneChromePosition: Equatable, Sendable {
    let isTopLeft: Bool
    let isTopEdge: Bool
    let hasSplits: Bool

    static func root(hasSplits: Bool) -> MacTerminalPaneChromePosition {
        MacTerminalPaneChromePosition(
            isTopLeft: true,
            isTopEdge: true,
            hasSplits: hasSplits
        )
    }

    func children(
        for direction: TerminalSplitDirection
    ) -> (first: MacTerminalPaneChromePosition, second: MacTerminalPaneChromePosition) {
        switch direction {
        case .horizontal:
            return (
                first: MacTerminalPaneChromePosition(
                    isTopLeft: isTopLeft,
                    isTopEdge: isTopEdge,
                    hasSplits: true
                ),
                second: MacTerminalPaneChromePosition(
                    isTopLeft: false,
                    isTopEdge: isTopEdge,
                    hasSplits: true
                )
            )
        case .vertical:
            return (
                first: MacTerminalPaneChromePosition(
                    isTopLeft: isTopLeft,
                    isTopEdge: isTopEdge,
                    hasSplits: true
                ),
                second: MacTerminalPaneChromePosition(
                    isTopLeft: false,
                    isTopEdge: false,
                    hasSplits: true
                )
            )
        }
    }
}

struct MacTerminalPaneChromeActions {
    let hasStatsTab: Bool
    let onOpenNewTerminal: () -> Void
    let onBrowseRex: (() -> Void)?
    let onOpenNewFiles: () -> Void
    let onOpenStats: () -> Void
    let onOpenSettings: () -> Void
    let onEditServer: () -> Void
    let onDuplicateServer: () -> Void
    let onDisconnect: () -> Void
    let onAnimatedClosePane: (TerminalTab, UUID) -> Void
}

struct MacTerminalPaneHeaderBar: View {
    let paneId: UUID
    let server: Server
    let fallbackTitle: String
    let position: MacTerminalPaneChromePosition
    let isFocused: Bool
    let isSplitZoomed: Bool
    let connectionState: ConnectionState
    let backgroundColor: Color
    let foregroundColor: Color
    @ObservedObject var titleStore: TerminalPaneTitleStore
    let canSplitRight: Bool
    let canSplitDown: Bool
    let canToggleZoom: Bool
    let canClosePane: Bool
    let chromeActions: MacTerminalPaneChromeActions?
    let onFocus: () -> Void
    let onSplitCommand: (TerminalSplitCommand) -> Void

    @EnvironmentObject private var windowChrome: MacWindowChromeState

    private var isInactiveSplit: Bool {
        position.hasSplits && !isFocused
    }

    private var showsActionButtons: Bool {
        !isInactiveSplit
    }

    private var displayTitle: String {
        let title = titleStore.displayTitle(forPane: paneId, fallback: fallbackTitle) ?? fallbackTitle
        return title.isEmpty ? server.name : title
    }

    private var subtitleText: String? {
        let title = displayTitle
        guard title != server.name else { return nil }
        return server.name
    }

    private var statusColor: Color {
        switch connectionState {
        case .connected:
            return .green
        case .connecting, .reconnecting:
            return .orange
        case .disconnected, .idle:
            return foregroundColor.opacity(0.4)
        case .failed:
            return .red
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            headerDragRegion.frame(minWidth: 0).clipped()
            if showsActionButtons {
                ViewThatFits(in: .horizontal) {
                    actionButtons.fixedSize()
                    actionsMenu(compact: true)
                }
                .layoutPriority(1)
            }
        }
        .macDetailHeaderLeadingPadding(
            windowChrome: windowChrome,
            base: 10,
            applies: position.isTopLeft
        )
        .padding(.trailing, 8)
        .frame(height: windowChrome.metrics.headerHeight)
        .background(backgroundColor)
    }

    @ViewBuilder
    private var headerDragRegion: some View {
        ZStack(alignment: .leading) {
            if position.isTopEdge {
                MacWindowDragArea()
            } else {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onFocus()
                    }
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor.opacity(isInactiveSplit ? 0.45 : 1))
                    .frame(width: 6, height: 6)

                Text(verbatim: ">_")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(foregroundColor.opacity(isInactiveSplit ? 0.34 : 0.72))

                Text(displayTitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(foregroundColor.opacity(isInactiveSplit ? 0.38 : 0.90))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let subtitle = subtitleText {
                    Text(subtitle)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(foregroundColor.opacity(isInactiveSplit ? 0.24 : 0.48))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .simultaneousGesture(
            TapGesture().onEnded {
                if !isFocused {
                    onFocus()
                }
            }
        )
    }

    @ViewBuilder
    private var actionButtons: some View {
        HStack(spacing: 2) {
            MacCompactHeaderButton(
                systemImage: "rectangle.split.2x1",
                help: String(localized: "Split Right") + " (⌘D)",
                foregroundColor: foregroundColor,
                isEnabled: canSplitRight,
                accessibilityIdentifier: "vvterm.header.splitRight"
            ) {
                onSplitCommand(.splitRight)
            }

            MacCompactHeaderButton(
                systemImage: "rectangle.split.1x2",
                help: String(localized: "Split Down") + " (⇧⌘D)",
                foregroundColor: foregroundColor,
                isEnabled: canSplitDown,
                accessibilityIdentifier: "vvterm.header.splitDown"
            ) {
                onSplitCommand(.splitDown)
            }

            MacCompactHeaderButton(
                systemImage: isSplitZoomed
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right",
                help: isSplitZoomed
                    ? String(localized: "Unzoom Split") + " (⇧⌘↩)"
                    : String(localized: "Zoom Split") + " (⇧⌘↩)",
                foregroundColor: foregroundColor,
                isActive: isSplitZoomed,
                isEnabled: canToggleZoom,
                accessibilityIdentifier: "vvterm.header.zoomSplit"
            ) {
                onSplitCommand(.toggleZoom)
            }

            MacCompactHeaderButton(
                systemImage: "xmark",
                help: String(localized: "Close Pane") + " (⇧⌘W)",
                foregroundColor: foregroundColor,
                isEnabled: canClosePane,
                accessibilityIdentifier: "vvterm.header.closePane"
            ) {
                onSplitCommand(.closeFocusedPane)
            }

            if chromeActions != nil { actionsMenu(compact: false) }
        }
    }

    private func actionsMenu(compact: Bool) -> some View {
        MacCompactHeaderMenu(
            systemImage: "ellipsis",
            help: String(localized: "Server Actions"),
            foregroundColor: foregroundColor,
            accessibilityIdentifier: "vvterm.header.serverMenu"
        ) {
            if compact {
                Button("Split Right") { onSplitCommand(.splitRight) }.disabled(!canSplitRight)
                Button("Split Down") { onSplitCommand(.splitDown) }.disabled(!canSplitDown)
                Button(isSplitZoomed ? String(localized: "Unzoom Split") : String(localized: "Zoom Split")) {
                    onSplitCommand(.toggleZoom)
                }
                .disabled(!canToggleZoom)
                Button("Close Pane") { onSplitCommand(.closeFocusedPane) }.disabled(!canClosePane)
                Divider()
            }
            if let chromeActions {
                Button {
                    chromeActions.onOpenNewTerminal()
                } label: {
                    Label("New Terminal", systemImage: "terminal")
                }

                if let browse = chromeActions.onBrowseRex {
                    Button(action: browse) {
                        Label("Browse Rex Sessions…", image: "RemoteSessionBackend-rex")
                    }
                }

                if server.connectionMode.supportsSSHServices {
                    Button {
                        chromeActions.onOpenNewFiles()
                    } label: {
                        Label("New Files", systemImage: "folder")
                    }

                    Button {
                        chromeActions.onOpenStats()
                    } label: {
                        Label(
                            chromeActions.hasStatsTab ? "Show Activity Monitor" : "Open Activity Monitor",
                            systemImage: "chart.bar.xaxis"
                        )
                    }
                }
                Divider()

                Button {
                    chromeActions.onOpenSettings()
                } label: {
                    Label("Settings", systemImage: "gear")
                }

                Button {
                    chromeActions.onEditServer()
                } label: {
                    Label("Edit Server", systemImage: "pencil")
                }

                Button {
                    chromeActions.onDuplicateServer()
                } label: {
                    Label("Duplicate", systemImage: "plus.square.on.square")
                }

                Divider()

                Button(role: .destructive) {
                    chromeActions.onDisconnect()
                } label: {
                    Label("Disconnect", systemImage: "xmark.circle")
                }
            }
        }
    }
}
#endif
