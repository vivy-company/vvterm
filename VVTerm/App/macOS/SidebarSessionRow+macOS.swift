#if os(macOS)
import SwiftUI

struct SidebarSessionRow<Content: View>: View {
    let selected: Bool
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var hovering = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        HStack(spacing: 4) {
            content()
                .foregroundStyle(Color(nsColor: selected || hovering ? .labelColor : .secondaryLabelColor))
            if hovering || voiceOver {
                SidebarCloseButton(title: "Close Tab", action: close)
            }
        }
        .padding(.trailing, 6)
        .background {
            if selected {
                Color.clear.adaptiveGlassAccessible().allowsHitTesting(false)
            } else if hovering {
                Capsule().fill(Color.sidebarHoverFill)
            }
        }
        .contentShape(Capsule())
        .onHover { hovering = $0 }
    }
}
#endif
