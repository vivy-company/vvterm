#if os(macOS)
import AppKit
import SwiftUI

struct SidebarTabHover {
    let destination: SessionDestination
    let rowIndex: Int
    weak var anchor: NSView?
}

extension EnvironmentValues {
    @Entry var sidebarTabHover: SidebarTabHover?
}

/// Resolve each movement against the displayed order, even when the pointer
/// jumps across several rows without entering the space between them.
struct SidebarTabHoverTracking: ViewModifier {
    let destinations: [SessionDestination]
    let isDragging: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hover: SidebarTabHover?

    func body(content: Content) -> some View {
        content
            .environment(\.sidebarTabHover, hover)
            .background {
                if isEnabled && !isDragging && !destinations.isEmpty {
                    SidebarHoverArea { location in
                        guard let location,
                              let index = SessionTabLiveReorderPolicy.rowIndex(
                                at: location.point.y, count: destinations.count
                              ) else {
                            if hover != nil { hover = nil }
                            return
                        }
                        let destination = destinations[index]
                        guard hover?.destination != destination || hover?.anchor !== location.view else { return }
                        hover = SidebarTabHover(destination: destination, rowIndex: index, anchor: location.view)
                    }
                    .id(destinations)
                    .onDisappear { hover = nil }
                }
            }
    }
}
#endif
