#if os(macOS)
import AppKit
import SwiftUI

struct SidebarTabBounds: PreferenceKey {
    static var defaultValue: [SessionDestination: Anchor<CGRect>] { [:] }

    static func reduce(
        value: inout [SessionDestination: Anchor<CGRect>],
        nextValue: () -> [SessionDestination: Anchor<CGRect>]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

struct SidebarTabHover {
    let destination: SessionDestination
    let frame: CGRect
    weak var anchor: NSView?

    static func destination(at point: CGPoint, in frames: [SessionDestination: CGRect]) -> SessionDestination? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        return frames.first { $0.value.contains(point) }?.key
    }
}

extension EnvironmentValues {
    @Entry var sidebarTabHover: SidebarTabHover?
}

/// Measure all rows in one sidebar coordinate space, including the close button.
/// The pointer can stay still while tabs open, close or change order.
struct SidebarTabHoverTracking: ViewModifier {
    let isDragging: Bool
    @State private var hover: SidebarTabHover?

    func body(content: Content) -> some View {
        content
            .environment(\.sidebarTabHover, isDragging ? nil : hover)
            .backgroundPreferenceValue(SidebarTabBounds.self) { anchors in
                if !isDragging && !anchors.isEmpty {
                    GeometryReader { geometry in
                        let frames = anchors.mapValues { geometry[$0] }
                        SidebarHoverArea(tracksWindowMovement: true) { location in
                            if let location, let hover, hover.anchor === location.view,
                               hover.frame.contains(location.point), frames[hover.destination] == hover.frame {
                                return
                            }
                            guard let location,
                                  let destination = SidebarTabHover.destination(at: location.point, in: frames),
                                  let frame = frames[destination] else {
                                if hover != nil { hover = nil }
                                return
                            }
                            hover = SidebarTabHover(destination: destination, frame: frame, anchor: location.view)
                        }
                    }
                    .onDisappear { hover = nil }
                }
            }
    }
}
#endif
