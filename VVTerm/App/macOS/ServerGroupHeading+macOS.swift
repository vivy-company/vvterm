#if os(macOS)
import SwiftUI

struct ServerGroupHeading<Options: View>: View {
    let server: Server
    @Binding var expanded: Bool
    var statusIndicator: SessionConnectionStatus.Indicator? = nil
    let tabButtons: [ConnectionViewTabID]
    let hasStatsTab: Bool
    let onOpenStats: () -> Void
    let onNewFiles: () -> Void
    let onNewTerminal: () -> Void
    @ViewBuilder let options: () -> Options

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @FocusState private var focus: Control?

    private enum Control: Hashable { case title, tab(ConnectionViewTabID), options, disclosure }

    var body: some View {
        let showsControls = hovering || focus != nil || voiceOver
        let controlColor = Color(nsColor: .secondaryLabelColor)
        HStack(spacing: 2) {
            Button(action: toggle) {
                title
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .focused($focus, equals: .title)
            .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
            .accessibilityIdentifier("vvterm.sessions.server.\(server.id)")

            ForEach(tabButtons) { tab in
                tabButton(tab)
                    .focused($focus, equals: .tab(tab))
                    .accessibilityValue(Text(verbatim: server.name))
                    .opacity(showsControls ? 1 : 0)
            }

            ServerGroupHeadingMenuButton(
                systemImage: "slider.horizontal.3",
                fontSize: 10,
                help: String(localized: "Server Options"),
                content: options
            )
            .focused($focus, equals: .options)
            .accessibilityLabel(Text("Server Options"))
            .accessibilityValue(Text(verbatim: server.name))
            .accessibilityIdentifier("vvterm.sessions.options.\(server.id)")
            .opacity(showsControls ? 1 : 0)

            ServerGroupHeadingIconButton(
                systemImage: "chevron.down",
                fontSize: 10.5,
                rotation: expanded ? 0 : -90,
                flipsForRTL: true,
                width: 22,
                help: expanded ? String(localized: "Collapse") : String(localized: "Expand"),
                action: toggle
            )
            .focused($focus, equals: .disclosure)
            .accessibilityLabel(expanded ? Text("Collapse") : Text("Expand"))
            .accessibilityValue(Text(verbatim: server.name))
            .opacity(showsControls ? 1 : 0)
        }
        .buttonStyle(.plain)
        .font(.caption.weight(.medium))
        .foregroundStyle(controlColor)
        .padding(.leading, 14)
        .padding(.trailing, 5)
        .contentShape(Rectangle())
        .background {
            SidebarHoverArea { anchor in
                let inside = anchor != nil
                if hovering != inside { hovering = inside }
            }
        }
        .onDisappear { hovering = false }
    }

    private func tabButton(_ tab: ConnectionViewTabID) -> some View {
        let label: String
        let action: () -> Void
        let identifier: String
        switch tab {
        case .stats:
            label = hasStatsTab ? String(localized: "Show Activity Monitor") : String(localized: "Open Activity Monitor")
            action = onOpenStats
            identifier = "openStats"
        case .files:
            label = String(localized: "New Files")
            action = onNewFiles
            identifier = "addFiles"
        case .terminal:
            label = String(localized: "New Terminal")
            action = onNewTerminal
            identifier = "addTab"
        }
        return ServerGroupHeadingIconButton(systemImage: tab.icon, help: label, action: action)
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityIdentifier("vvterm.sessions.\(identifier).\(server.id)")
    }

    private func toggle() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 1)) {
            expanded.toggle()
        }
    }

    private var title: some View {
        HStack(spacing: 5) {
            ServerIconView(server: server, size: 12)
            Text(server.name).lineLimit(1).truncationMode(.tail)
            if let statusIndicator {
                Circle()
                    .fill(statusIndicator.color)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct ServerGroupHeadingIconButton: View {
    let systemImage: String
    var fontSize: CGFloat = 11
    var rotation: Double = 0
    var flipsForRTL: Bool = false
    var width: CGFloat = 20
    let help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(Color(nsColor: isHovering ? .labelColor : .secondaryLabelColor))
                .rotationEffect(.degrees(rotation))
                .flipsForRightToLeftLayoutDirection(flipsForRTL)
                .frame(width: width, height: 24)
                .contentShape(Rectangle())
        }
        .help(help)
        .onHover { isHovering = $0 }
    }
}

private struct ServerGroupHeadingMenuButton<Content: View>: View {
    let systemImage: String
    var fontSize: CGFloat = 10
    let help: String
    @ViewBuilder let content: () -> Content

    @State private var isHovering = false

    var body: some View {
        Menu(content: content) {
            Image(systemName: systemImage)
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(Color(nsColor: isHovering ? .labelColor : .secondaryLabelColor))
                .frame(width: 20, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(help)
        .onHover { isHovering = $0 }
    }
}
#endif
