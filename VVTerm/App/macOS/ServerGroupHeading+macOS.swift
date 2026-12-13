#if os(macOS)
import SwiftUI

struct ServerGroupHeading<Options: View>: View {
    let server: Server
    @Binding var expanded: Bool
    var statusIndicator: SessionConnectionStatus.Indicator? = nil
    let showsTabButtons: Bool
    let hasStatsTab: Bool
    let onOpenStats: () -> Void
    let onNewFiles: () -> Void
    let onNewTerminal: () -> Void
    @ViewBuilder let options: () -> Options

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @FocusState private var focus: Control?

    private enum Control { case title, stats, files, terminal, options, disclosure }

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

            if showsTabButtons {
                if server.connectionMode.supportsSSHServices {
                    ServerGroupHeadingIconButton(
                        systemImage: "chart.bar.xaxis",
                        help: hasStatsTab ? String(localized: "Show Activity Monitor") : String(localized: "Open Activity Monitor"),
                        action: onOpenStats
                    )
                    .focused($focus, equals: .stats)
                    .accessibilityLabel(Text(hasStatsTab ? "Show Activity Monitor" : "Open Activity Monitor"))
                    .accessibilityValue(Text(verbatim: server.name))
                    .accessibilityIdentifier("vvterm.sessions.openStats.\(server.id)")
                    .opacity(showsControls ? 1 : 0)

                    ServerGroupHeadingIconButton(
                        systemImage: "folder",
                        help: String(localized: "New Files"),
                        action: onNewFiles
                    )
                    .focused($focus, equals: .files)
                    .accessibilityLabel(Text("New Files"))
                    .accessibilityValue(Text(verbatim: server.name))
                    .accessibilityIdentifier("vvterm.sessions.addFiles.\(server.id)")
                    .opacity(showsControls ? 1 : 0)
                }
                ServerGroupHeadingIconButton(
                    systemImage: "terminal",
                    help: String(localized: "New Terminal"),
                    action: onNewTerminal
                )
                .focused($focus, equals: .terminal)
                .accessibilityLabel(Text("New Terminal"))
                .accessibilityValue(Text(verbatim: server.name))
                .accessibilityIdentifier("vvterm.sessions.addTab.\(server.id)")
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
