#if os(macOS)
import AppKit
import SwiftUI

/// Presents a non-activating, click-through Liquid Glass floating tooltip card
/// beside a macOS anchor view (for example, to the trailing edge of a sidebar row).
@MainActor
final class MacFloatingTooltipPresenter {
    weak var anchorView: NSView?
    private var panel: NSPanel?

    private static let shadowPadding: CGFloat = 16

    func show<Content: View>(
        relativeTo anchorView: NSView,
        @ViewBuilder content: () -> Content
    ) {
        guard let parentWindow = anchorView.window else { return }

        let paddedContent = content()
            .padding(Self.shadowPadding)
        let hostingView = NSHostingView(rootView: AnyView(paddedContent))
        hostingView.safeAreaRegions = []
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        let paddedSize = hostingView.fittingSize
        let cardSize = NSSize(
            width: max(paddedSize.width - Self.shadowPadding * 2, 0),
            height: max(paddedSize.height - Self.shadowPadding * 2, 0)
        )
        guard cardSize.width > 0, cardSize.height > 0 else { return }

        let anchorRectInWindow = anchorView.convert(anchorView.bounds, to: nil)
        let anchorRectOnScreen = parentWindow.convertToScreen(anchorRectInWindow)
        let screenFrame = (parentWindow.screen ?? NSScreen.main)?.visibleFrame

        let cardOrigin = Self.resolveOrigin(
            anchorRect: anchorRectOnScreen,
            panelSize: cardSize,
            visibleScreenFrame: screenFrame
        )
        let panelFrame = NSRect(
            x: cardOrigin.x - Self.shadowPadding,
            y: cardOrigin.y - Self.shadowPadding,
            width: paddedSize.width,
            height: paddedSize.height
        )

        let panel = self.panel ?? makePanel()
        panel.appearance = parentWindow.effectiveAppearance
        panel.contentView = hostingView
        panel.setFrame(panelFrame, display: true)
        if panel.parent !== parentWindow {
            panel.parent?.removeChildWindow(panel)
            parentWindow.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        self.panel = panel
    }

    func dismiss() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        panel.contentView = nil
    }

    isolated deinit {
        dismiss()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Native Liquid Glass renders its own elevation shadow & specular bezel;
        // disabling the borderless window-server shadow prevents a dark backing halo.
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.level = .floating
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.animationBehavior = .utilityWindow
        return panel
    }

    nonisolated static func resolveOrigin(
        anchorRect: NSRect,
        panelSize: NSSize,
        visibleScreenFrame: NSRect?,
        horizontalGap: CGFloat = 8
    ) -> NSPoint {
        var x = anchorRect.maxX + horizontalGap
        // Align top of tooltip close to top of the hovered row (slightly lifted).
        var y = anchorRect.maxY - panelSize.height + 4

        if let screen = visibleScreenFrame {
            if x + panelSize.width > screen.maxX - 8 {
                let flippedX = anchorRect.minX - horizontalGap - panelSize.width
                if flippedX >= screen.minX + 8 {
                    x = flippedX
                } else {
                    x = max(screen.minX + 8, screen.maxX - panelSize.width - 8)
                }
            }
            if y < screen.minY + 8 {
                y = screen.minY + 8
            }
            if y + panelSize.height > screen.maxY - 8 {
                y = max(screen.minY + 8, screen.maxY - panelSize.height - 8)
            }
        }

        return NSPoint(x: round(x), y: round(y))
    }
}

/// Invisible NSView anchor that reports its AppKit view to SwiftUI for tooltip positioning.
struct MacTooltipAnchorRepresentable: NSViewRepresentable {
    let onViewChange: (NSView?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = AnchorNSView()
        view.onWindowChange = onViewChange
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let anchor = nsView as? AnchorNSView {
            anchor.onWindowChange = onViewChange
            onViewChange(anchor.window == nil ? nil : anchor)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? AnchorNSView)?.onWindowChange?(nil)
    }

    private final class AnchorNSView: NSView {
        var onWindowChange: ((NSView?) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?(window == nil ? nil : self)
        }
    }
}

struct SidebarTabTooltipCard: View {
    let serverName: String
    let entry: SessionListEntry

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private static let cornerRadius: CGFloat = 14

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        cardBody
            .modifier(TooltipGlassSurfaceModifier(shape: shape, reduceTransparency: reduceTransparency))
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(headerTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            detailsContent
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minWidth: 210, maxWidth: 300, alignment: .leading)
    }

    private var headerTitle: String {
        if entry.title == serverName {
            return entry.title
        }
        return "\(entry.title) | \(serverName)"
    }

    @ViewBuilder
    private var detailsContent: some View {
        switch entry.id {
        case .terminal:
            if entry.panes.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(entry.panes) { pane in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "terminal")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text(pane.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.9))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 8)
                            Text(pane.status.label)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else if let pane = entry.panes.first {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "terminal")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(pane.transport.rawValue.uppercased())
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                    if !pane.remoteSession.isEmpty,
                       pane.remoteSession.caseInsensitiveCompare("off") != .orderedSame {
                        Text("· \(pane.remoteSession)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text(pane.status.label)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        case .files:
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(String(localized: "Files"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.9))
                    Spacer(minLength: 8)
                    Text(entry.statusLabel)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                if let path = entry.path, !path.isEmpty {
                    Text(path)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
        case .stats:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(String(localized: "Activity Monitor"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.9))
                Spacer(minLength: 8)
                Text(entry.statusLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct TooltipGlassSurfaceModifier: ViewModifier {
    let shape: RoundedRectangle
    let reduceTransparency: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.16), lineWidth: 1))
                .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
        } else if #available(macOS 26.0, *) {
            #if swift(>=6.1)
            content
                .glassEffect(.clear, in: shape)
                .shadow(color: .black.opacity(0.24), radius: 12, y: 5)
            #else
            fallbackSurface(content)
            #endif
        } else {
            fallbackSurface(content)
        }
    }

    private func fallbackSurface(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
            .shadow(color: .black.opacity(0.24), radius: 12, y: 5)
    }
}
#endif
