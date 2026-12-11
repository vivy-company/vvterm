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

    @State private var hovering = false
    @State private var hoverTooltipTask: Task<Void, Never>?
    @State private var tooltipPresenter: MacFloatingTooltipPresenter?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        HStack(spacing: 4) {
            content()
                .foregroundStyle(
                    Color(nsColor: selected || hovering || isDragging ? .labelColor : .secondaryLabelColor)
                )
            if (hovering || voiceOver) && !isDragging {
                SidebarCloseButton(title: "Close Tab", action: {
                    cancelTooltip()
                    close()
                })
            }
        }
        .padding(.trailing, 6)
        .background {
            if hovering && !isDragging {
                MacTooltipAnchorRepresentable { view in
                    tooltipPresenter?.anchorView = view
                    if view == nil {
                        tooltipPresenter?.dismiss()
                    }
                }
            }
        }
        .background {
            if selected {
                Color.clear.adaptiveGlassAccessible().allowsHitTesting(false)
            } else if hovering || isDragging {
                Capsule().fill(Color.sidebarHoverFill)
            }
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
        .onHover { isHovering in
            hovering = isHovering
            if isHovering && !isDragging {
                scheduleTooltip()
            } else {
                cancelTooltip()
            }
        }
        .onChange(of: isDragging) { dragging in
            if dragging {
                cancelTooltip()
            }
        }
        .onChange(of: selected) { _ in
            cancelTooltip()
        }
        .onDisappear {
            cancelTooltip()
        }
    }

    private func scheduleTooltip() {
        hoverTooltipTask?.cancel()
        if tooltipPresenter == nil {
            tooltipPresenter = MacFloatingTooltipPresenter()
        }
        hoverTooltipTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled,
                  hovering,
                  !isDragging,
                  let presenter = tooltipPresenter,
                  let anchorView = presenter.anchorView else {
                return
            }
            presenter.show(relativeTo: anchorView) {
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
