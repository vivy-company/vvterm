#if os(macOS)
import AppKit
import Combine
import QuartzCore
import SwiftUI

/// Interpolates a tile's origin and size smoothly on the active SwiftUI animation
/// curve rather than snapping frame changes on frame 1.
private struct AnimatableTileRectModifier: ViewModifier, Animatable {
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var height: CGFloat
    var scale: CGFloat
    var opacity: Double
    let onCloseFinished: () -> Void

    var animatableData: AnimatablePair<
        AnimatablePair<CGFloat, CGFloat>,
        AnimatablePair<
            AnimatablePair<CGFloat, CGFloat>,
            AnimatablePair<CGFloat, Double>
        >
    > {
        get {
            AnimatablePair(
                AnimatablePair(x, y),
                AnimatablePair(
                    AnimatablePair(width, height),
                    AnimatablePair(scale, opacity)
                )
            )
        }
        set {
            x = newValue.first.first
            y = newValue.first.second
            width = newValue.second.first.first
            height = newValue.second.first.second
            scale = newValue.second.second.first
            opacity = newValue.second.second.second
        }
    }

    func body(content: Content) -> some View {
        let safeWidth = max(width, 0)
        let safeHeight = max(height, 0)
        content
            .frame(width: safeWidth, height: safeHeight)
            .scaleEffect(scale)
            .opacity(opacity)
            .position(x: x + safeWidth / 2, y: y + safeHeight / 2)
            .onChange(of: scale == MacTerminalSplitTileAnimation.closingScale) { finished in
                if #unavailable(macOS 14), finished { onCloseFinished() }
            }
    }
}

/// Flat Hyprland-style tiling canvas for macOS terminal splits.
/// Keeps every pane's view identity stable across splits, closes, and zooms so
/// SwiftUI smoothly interpolates pane rects and pop-in/out transitions without
/// tearing down Ghostty Metal surfaces.
struct MacTerminalSplitTileCanvas<PaneContent: View>: View {
    let layout: TerminalSplitNode?
    let rootPaneId: UUID
    let focusedPaneId: UUID
    let isSplitZoomed: Bool
    let closingPaneId: UUID?
    let onCloseFinished: (UUID) -> Void
    let dividerColor: Color
    let onFocusPane: (UUID) -> Void
    let onUpdateRatio: (TerminalSplitNode, Double) -> Void
    let onEqualize: () -> Void
    @ViewBuilder let paneContent: (UUID, MacTerminalPaneChromePosition) -> PaneContent

    @AppStorage(TerminalDefaults.focusPaneOnHoverKey) private var focusPaneOnHover = TerminalDefaults.defaultFocusPaneOnHover
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var windowChrome: MacWindowChromeState
    @State private var isDraggingDivider = false

    private struct LayoutAnimationKey: Equatable {
        let layout: TerminalSplitNode?
        let isSplitZoomed: Bool
    }

    private var animationKey: LayoutAnimationKey {
        LayoutAnimationKey(
            layout: layout,
            isSplitZoomed: isSplitZoomed
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let resolved = TerminalSplitTileLayout.resolve(
                layout: layout,
                rootPaneId: rootPaneId,
                focusedPaneId: focusedPaneId,
                isSplitZoomed: isSplitZoomed,
                closingPaneId: closingPaneId,
                in: proxy.size,
                leadingInset: windowChrome.isSidebarCollapsed ? windowChrome.metrics.collapsedDetailLeadingInset : 0
            )
            let zoomActive = isSplitZoomed
                && resolved.hasSplits
                && closingPaneId != focusedPaneId

            ZStack(alignment: .topLeading) {
                ForEach(resolved.panes) { pane in
                    let isHiddenByZoom = zoomActive && !pane.isClosing && pane.id != focusedPaneId
                    let scale = pane.isClosing
                        ? MacTerminalSplitTileAnimation.closingScale
                        : (isHiddenByZoom ? 0.96 : 1.0)
                    let opacity: Double = (pane.isClosing || isHiddenByZoom) ? 0 : 1
                    let insertionAnchor = UnitPoint(
                        x: proxy.size.width > 0 ? pane.rect.midX / proxy.size.width : 0.5,
                        y: proxy.size.height > 0 ? pane.rect.midY / proxy.size.height : 0.5
                    )

                    paneContent(pane.id, pane.position)
                        .onHover { hovering in
                            guard MacTerminalPaneHoverFocusPolicy.shouldFocus(
                                settingEnabled: focusPaneOnHover,
                                hasSplits: resolved.hasSplits,
                                isHovering: hovering,
                                isAlreadyFocused: pane.id == focusedPaneId,
                                isHiddenOrClosing: isHiddenByZoom || pane.isClosing,
                                isDraggingDivider: isDraggingDivider,
                                isApplicationActive: NSApp.isActive,
                                hasAttachedSheet: NSApp.keyWindow?.attachedSheet != nil,
                                hasPressedMouseButtons: NSEvent.pressedMouseButtons != 0
                            ) else { return }
                            onFocusPane(pane.id)
                        }
                        .modifier(
                            AnimatableTileRectModifier(
                                x: pane.rect.origin.x,
                                y: pane.rect.origin.y,
                                width: max(pane.rect.width, 0),
                                height: max(pane.rect.height, 0),
                                scale: scale,
                                opacity: opacity,
                                onCloseFinished: { onCloseFinished(pane.id) }
                            )
                        )
                        .allowsHitTesting(!isHiddenByZoom && !pane.isClosing)
                        .zIndex(paneZIndex(for: pane, zoomActive: zoomActive))
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .asymmetric(
                                    insertion: .scale(scale: 0.92, anchor: insertionAnchor)
                                        .combined(with: .opacity),
                                    removal: .identity
                                )
                        )
                }

                ForEach(resolved.dividers) { divider in
                    SplitDividerHitView(
                        divider: divider,
                        restColor: NSColor(dividerColor),
                        isHidden: zoomActive,
                        isDragging: $isDraggingDivider,
                        onUpdateRatio: onUpdateRatio,
                        onEqualize: onEqualize
                    )
                    .frame(width: divider.hitSize.width, height: divider.hitSize.height)
                    .position(divider.center)
                    .zIndex(1)
                }
            }
            .animation(
                reduceMotion || isDraggingDivider ? nil : MacTerminalSplitTileAnimation.spring,
                value: animationKey
            )
        }
    }

    private func paneZIndex(
        for pane: TerminalSplitTileLayout.Pane,
        zoomActive: Bool
    ) -> Double {
        if pane.isClosing {
            return 3
        }
        if zoomActive && pane.id == focusedPaneId {
            return 2
        }
        return 0
    }
}

/// AppKit-backed interactive split divider that sits above adjacent
/// `TerminalScrollView` NSViews so its 10pt grab strip always wins hit-testing,
/// displays a native resize cursor without fighting Ghostty's I-beam cursor,
/// and highlights smoothly on hover/drag.
private struct SplitDividerHitView: NSViewRepresentable {
    let divider: TerminalSplitTileLayout.DividerItem
    let restColor: NSColor
    let isHidden: Bool
    @Binding var isDragging: Bool
    let onUpdateRatio: (TerminalSplitNode, Double) -> Void
    let onEqualize: () -> Void

    func makeNSView(context: Context) -> SplitDividerNSView {
        let view = SplitDividerNSView(divider: divider, restColor: restColor)
        applyConfiguration(to: view)
        return view
    }

    func updateNSView(_ nsView: SplitDividerNSView, context: Context) {
        applyConfiguration(to: nsView)
    }

    private func applyConfiguration(to view: SplitDividerNSView) {
        view.currentDivider = divider
        view.restColor = restColor
        view.isHidden = isHidden
        if isHidden {
            view.resetInteractionState()
        }
        view.onDraggingChange = { dragging in
            if isDragging != dragging {
                isDragging = dragging
            }
        }
        view.onUpdateRatio = onUpdateRatio
        view.onEqualize = onEqualize
        view.refreshAppearance(animated: false)
    }
}
#endif
