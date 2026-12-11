#if os(macOS)
import SwiftUI

struct ServerGroupHeading<Options: View>: View {
    let server: Server
    @Binding var expanded: Bool
    let addTab: (() -> Void)?
    @ViewBuilder let options: () -> Options

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @FocusState private var focus: Control?

    private enum Control { case title, addTab, options, disclosure }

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
            if let addTab {
                Button(action: addTab) {
                    Image(systemName: "plus.circle")
                        .foregroundStyle(controlColor)
                        .frame(width: 20, height: 24)
                        .contentShape(Rectangle())
                }
                .focused($focus, equals: .addTab)
                .accessibilityLabel(Text("New Tab"))
                .accessibilityValue(Text(verbatim: server.name))
                .accessibilityIdentifier("vvterm.sessions.addTab.\(server.id)")
                .help("New Tab")
                .opacity(showsControls ? 1 : 0)
            }

            Menu(content: options) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 10))
                    .foregroundStyle(controlColor)
                    .frame(width: 20, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .focused($focus, equals: .options)
            .accessibilityLabel(Text("Server Options"))
            .accessibilityValue(Text(verbatim: server.name))
            .accessibilityIdentifier("vvterm.sessions.options.\(server.id)")
            .opacity(showsControls ? 1 : 0)

            Button(action: toggle) {
                Image(systemName: "chevron.down")
                    .foregroundStyle(controlColor)
                    .rotationEffect(.degrees(expanded ? 0 : -90))
                    .flipsForRightToLeftLayoutDirection(true)
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .focused($focus, equals: .disclosure)
            .accessibilityLabel(expanded ? Text("Collapse") : Text("Expand"))
            .accessibilityValue(Text(verbatim: server.name))
            .opacity(showsControls ? 1 : 0)
        }
        .buttonStyle(.plain)
        .font(.caption.weight(.medium))
        .foregroundStyle(controlColor)
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private func toggle() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 1)) {
            expanded.toggle()
        }
    }

    private var title: some View {
        HStack(spacing: 4) {
            ServerIconView(server: server, size: 12)
            Text(server.name).lineLimit(1).truncationMode(.tail)
        }
    }
}
#endif
