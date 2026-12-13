#if os(macOS)
import AppKit
import SwiftUI

struct SidebarSessionRow<Content: View>: View {
    let entry: SessionListEntry
    let serverName: String
    let selected: Bool
    let isDragging: Bool
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    @Environment(\.sidebarTabHover) private var hover
    @Environment(\.isEnabled) private var isEnabled
    @State private var hoverTooltipTask: Task<Void, Never>?
    @State private var tooltipPresenter: MacFloatingTooltipPresenter?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private var hovering: Bool { hover?.destination == entry.id }

    var body: some View {
        let showsClose = (hovering || voiceOver) && !isDragging
        HStack(spacing: 4) {
            content()
                .foregroundStyle(
                    Color(nsColor: selected || hovering || isDragging ? .labelColor : .secondaryLabelColor)
                )
            SidebarCloseButton(title: "Close Tab") {
                cancelTooltip()
                close()
            }
            .opacity(showsClose ? 1 : 0)
            .allowsHitTesting(showsClose)
            .accessibilityHidden(!showsClose)
            .disabled(!showsClose)
        }
        .padding(.trailing, 6)
        .background {
            ZStack {
                if selected {
                    Color.clear.adaptiveGlassAccessible(interactive: false)
                }
                // Keep the pointer highlight in place when selection changes.
                Capsule().fill(hovering || isDragging ? Color.sidebarHoverFill : .clear)
            }
            .allowsHitTesting(false)
            .transaction { $0.animation = nil }
        }
        .overlay {
            if isDragging && !selected {
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .scaleEffect(isDragging ? 1.02 : 1.0)
        .shadow(
            color: .black.opacity(isDragging ? 0.22 : 0),
            radius: isDragging ? 8 : 0,
            y: isDragging ? 3 : 0
        )
        .contentShape(Capsule())
        .anchorPreference(key: SidebarTabBounds.self, value: .bounds) { bounds in
            isEnabled ? [entry.id: bounds] : [:]
        }
        .onChange(of: hovering ? hover?.frame : nil) { frame in
            cancelTooltip()
            if frame != nil, !isDragging, let hover {
                scheduleTooltip(for: hover)
            }
        }
        .onDisappear { cancelTooltip() }
        .onChange(of: selected) { _ in
            cancelTooltip()
        }
    }

    private func scheduleTooltip(for hover: SidebarTabHover) {
        if tooltipPresenter == nil {
            tooltipPresenter = MacFloatingTooltipPresenter()
        }
        hoverTooltipTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled,
                  hovering,
                  !isDragging,
                  let presenter = tooltipPresenter,
                  let anchor = hover.anchor, anchor.window != nil else {
                return
            }
            presenter.show(relativeTo: anchor, rect: hover.frame) {
                SidebarTabTooltipCard(serverName: serverName, entry: entry)
            }
        }
    }

    private func cancelTooltip() {
        hoverTooltipTask?.cancel()
        hoverTooltipTask = nil
        tooltipPresenter?.dismiss()
    }
}
#endif
