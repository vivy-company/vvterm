#if os(macOS)
import AppKit
import Combine
import SwiftUI

nonisolated struct MacWindowChromeMetrics: Equatable, Sendable {
    static let defaultHeaderHeight: CGFloat = 40
    static let defaultTrafficLightInset: CGFloat = 82
    static let fullScreenLeadingInset: CGFloat = 10
    static let trafficLightTrailingSpacing: CGFloat = 10
    static let sidebarToggleSize: CGFloat = 26
    static let sidebarToggleTrailingSpacing: CGFloat = 8

    var headerHeight: CGFloat
    var leadingTrafficLightInset: CGFloat
    var isFullScreen: Bool

    var collapsedDetailLeadingInset: CGFloat {
        leadingTrafficLightInset + Self.sidebarToggleSize + Self.sidebarToggleTrailingSpacing
    }

    static let `default` = MacWindowChromeMetrics(
        headerHeight: defaultHeaderHeight,
        leadingTrafficLightInset: defaultTrafficLightInset,
        isFullScreen: false
    )

    static func resolve(
        titlebarHeight: CGFloat,
        zoomButtonMaxX: CGFloat?,
        isFullScreen: Bool
    ) -> MacWindowChromeMetrics {
        let resolvedHeight: CGFloat
        if !isFullScreen, titlebarHeight.isFinite, titlebarHeight >= 28 {
            resolvedHeight = round(titlebarHeight)
        } else {
            resolvedHeight = defaultHeaderHeight
        }
        let leadingInset: CGFloat
        if isFullScreen {
            leadingInset = fullScreenLeadingInset
        } else if let zoomButtonMaxX, zoomButtonMaxX.isFinite, zoomButtonMaxX > 0 {
            leadingInset = ceil(zoomButtonMaxX + trafficLightTrailingSpacing)
        } else {
            leadingInset = defaultTrafficLightInset
        }
        return MacWindowChromeMetrics(
            headerHeight: resolvedHeight,
            leadingTrafficLightInset: leadingInset,
            isFullScreen: isFullScreen
        )
    }

    func approximatelyEquals(_ other: MacWindowChromeMetrics) -> Bool {
        abs(headerHeight - other.headerHeight) <= 0.5
            && abs(leadingTrafficLightInset - other.leadingTrafficLightInset) <= 0.5
            && isFullScreen == other.isFullScreen
    }
}

@MainActor
final class MacWindowChromeState: ObservableObject {
    @Published private(set) var metrics: MacWindowChromeMetrics = .default
    @Published var isSidebarCollapsed: Bool = false

    func toggleSidebar() {
        isSidebarCollapsed.toggle()
    }

    func update(from window: NSWindow) {
        let isFullScreen = window.styleMask.contains(.fullScreen)
        let titlebarHeight = max(window.frame.height - window.contentLayoutRect.height, 0)
        let zoomButtonMaxX: CGFloat?
        if let zoomButton = window.standardWindowButton(.zoomButton), !zoomButton.isHidden {
            zoomButtonMaxX = zoomButton.convert(zoomButton.bounds, to: nil).maxX
        } else {
            zoomButtonMaxX = nil
        }

        let next = MacWindowChromeMetrics.resolve(
            titlebarHeight: titlebarHeight,
            zoomButtonMaxX: zoomButtonMaxX,
            isFullScreen: isFullScreen
        )
        if !metrics.approximatelyEquals(next) {
            metrics = next
        }
    }
}

/// Transparent titlebar drag surface for custom compact macOS headers.
struct MacWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        WindowDragNSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowDragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else {
                super.mouseDown(with: event)
                return
            }

            if event.clickCount == 2 {
                let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
                switch action {
                case "Minimize":
                    window.performMiniaturize(nil)
                case "None":
                    break
                default:
                    window.performZoom(nil)
                }
                return
            }

            window.performDrag(with: event)
        }
    }
}

struct MacCompactHeaderButton: View {
    let systemImage: String
    let help: String
    var foregroundColor: Color = .primary
    var isActive: Bool = false
    var isEnabled: Bool = true
    var accessibilityIdentifier: String? = nil
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(iconColor)
                .frame(width: 26, height: 26)
                .background(
                    Circle()
                        .fill(backgroundFill)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(Text(help))
        .onHover { hovering in
            isHovering = hovering
        }
        .modifier(OptionalAccessibilityIdentifier(identifier: accessibilityIdentifier))
    }

    private var iconColor: Color {
        if !isEnabled {
            return foregroundColor.opacity(0.26)
        }
        if isActive || isHovering {
            return foregroundColor.opacity(0.95)
        }
        return foregroundColor.opacity(0.62)
    }

    private var backgroundFill: Color {
        guard isEnabled else { return .clear }
        if isActive {
            return foregroundColor.opacity(isHovering ? 0.20 : 0.14)
        }
        return isHovering ? foregroundColor.opacity(0.10) : .clear
    }
}

struct MacCompactHeaderMenu<Content: View>: View {
    let systemImage: String
    let help: String
    var foregroundColor: Color = .primary
    var accessibilityIdentifier: String? = nil
    @ViewBuilder let content: () -> Content

    @State private var isHovering = false

    var body: some View {
        Menu {
            content()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(foregroundColor.opacity(isHovering ? 0.95 : 0.62))
                .frame(width: 26, height: 26)
                .background(
                    Circle()
                        .fill(isHovering ? foregroundColor.opacity(0.10) : .clear)
                )
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help(help)
        .accessibilityLabel(Text(help))
        .onHover { hovering in
            isHovering = hovering
        }
        .modifier(OptionalAccessibilityIdentifier(identifier: accessibilityIdentifier))
    }
}

private struct OptionalAccessibilityIdentifier: ViewModifier {
    let identifier: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let identifier {
            content.accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}
#endif
