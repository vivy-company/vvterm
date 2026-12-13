#if os(iOS)
import SwiftUI

struct TerminalFloatingInputControl: View {
    let style: TerminalFloatingControlPreferences.ActiveStyle
    let preferences: TerminalFloatingControlPreferences
    let hasProAccess: Bool
    let voiceEnabled: Bool
    let terminalIsReady: Bool
    let phase: TerminalFloatingInputPhase
    let audioService: AudioService
    let onVoiceToggle: () -> Void
    let onCancelVoice: () -> Void
    let onShowKeyboard: () -> Void
    let onSendReturn: () -> Void
    let onSystemAction: (TerminalAccessorySystemActionID) -> Void
    let onMove: (Double, Double) -> Void
    let onHide: (TerminalFloatingControlPreferences.HiddenSide, Double) -> Void
    let onShow: () -> Void
    let onResetPosition: () -> Void

    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Namespace var controlMorphNamespace
    @State var dragState = DragState.idle

    let controlDragMinimumDistance: CGFloat = 10
    let edgeDragMinimumDistance: CGFloat = 4

    enum SecondaryAction: Hashable {
        case configured(TerminalFloatingControlPreferences.Action)
        case cancelVoice
    }

    nonisolated enum SecondarySlot: Int, CaseIterable, Hashable, Identifiable, Sendable {
        case first
        case second
        case third
        case fourth
        case fifth
        case sixth
        case seventh

        var id: Self { self }
    }

    struct SecondaryControlItem: Identifiable {
        let id: SecondarySlot
        let action: SecondaryAction
        let center: CGPoint
    }

    nonisolated enum GlassElementID: Hashable, Sendable {
        case primary
        case secondary(SecondarySlot)
    }

    enum DragState: Equatable {
        case idle
        case control(CGSize)
        case edge(CGSize)

        var controlTranslation: CGSize {
            switch self {
            case .idle: .zero
            case .control(let translation): translation
            case .edge: .zero
            }
        }

        var edgeTranslation: CGSize {
            switch self {
            case .idle, .control: .zero
            case .edge(let translation): translation
            }
        }

        var isDraggingControl: Bool {
            if case .control = self { return true }
            return false
        }
    }

    private var idleActionLayout: TerminalFloatingControlPreferences.ActionLayout {
        preferences.resolvedActionLayout(
            for: style,
            hasProAccess: hasProAccess,
            voiceEnabled: voiceEnabled
        )
    }

    private var secondaryActions: [SecondaryAction] {
        switch phase {
        case .starting, .recording:
            return [.cancelVoice]
        case .processing:
            return []
        case .pendingReturn:
            let maximumSystemActionCount = max(
                style.maximumSecondaryActionCount - 1,
                0
            )
            let systemActions: [TerminalAccessorySystemActionID] =
                idleActionLayout.allActions.compactMap { action in
                    guard case .system(let systemAction) = action else { return nil }
                    return systemAction
                }
            return ([TerminalFloatingControlPreferences.Action.keyboard]
                + systemActions
                    .prefix(maximumSystemActionCount)
                    .map(TerminalFloatingControlPreferences.Action.system))
                .map(SecondaryAction.configured)
        case .idle:
            return idleActionLayout.secondaryActions.map(SecondaryAction.configured)
        }
    }

    var mainButtonSize: CGFloat {
        TerminalFloatingControlLayout.mainButtonSize(for: style)
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let hiddenSide = preferences.hiddenSide,
                   phase.allowsHiding {
                    draggableEdgeHandle(for: hiddenSide, in: proxy)
                        .transition(.opacity)
                } else {
                    let bounds = anchorBounds(in: proxy)
                    let storedAnchor = TerminalFloatingControlLayout.center(
                        horizontalFraction: preferences.horizontalFraction,
                        verticalFraction: preferences.verticalFraction,
                        in: bounds
                    )
                    let controlAnchor = displayedAnchor(
                        from: storedAnchor,
                        bounds: bounds,
                        in: proxy
                    )
                    let currentSecondaryActions = secondaryActions
                    let placement = TerminalFloatingControlLayout.placement(
                        for: style,
                        anchorCenter: controlAnchor,
                        secondaryActionCount: currentSecondaryActions.count,
                        containerSize: proxy.size,
                        safeAreaInsets: proxy.safeAreaInsets
                    )
                    let secondaryItems = secondaryControlItems(
                        actions: currentSecondaryActions,
                        centers: placement.secondaryCenters
                    )

                    if phase.showsVoiceStatus {
                        voiceStatus(in: proxy, controlFrame: placement.frame)
                    }

                    groupedControl(
                        placement: placement,
                        secondaryItems: secondaryItems
                    )
                        .frame(
                            width: placement.frame.width,
                            height: placement.frame.height
                        )
                        .simultaneousGesture(
                            controlDragGesture(in: proxy, from: storedAnchor)
                        )
                        .position(placement.frameCenter)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("vvterm.terminal.floatingInputControl")
                        .accessibilityValue(
                            style == .radial
                                ? String(localized: "Radial Control")
                                : String(localized: "Compact Buttons")
                        )
                        .accessibilityAction(named: Text("Move Up")) {
                            moveVertically(by: -0.1)
                        }
                        .accessibilityAction(named: Text("Move Down")) {
                            moveVertically(by: 0.1)
                        }
                        .accessibilityAction(named: Text("Move to Left")) {
                            moveHorizontally(by: -0.1)
                        }
                        .accessibilityAction(named: Text("Move to Right")) {
                            moveHorizontally(by: 0.1)
                        }
                        .accessibilityAction(named: Text("Reset Position")) {
                            onResetPosition()
                        }
                        .modifier(
                            FloatingControlHideAccessibility(
                                isEnabled: phase.allowsHiding,
                                onHideLeft: { hideOnSide(.left) },
                                onHideRight: { hideOnSide(.right) }
                            )
                        )
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // Measure the full container; the layout applies its safe-area insets once.
        .ignoresSafeArea(.container)
        .animation(controlAnimation, value: phase)
        .animation(controlAnimation, value: preferences.hiddenSide)
    }

    private var controlAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.1)
            : .smooth(duration: 0.34)
    }

    private func draggableEdgeHandle(
        for side: TerminalFloatingControlPreferences.HiddenSide,
        in proxy: GeometryProxy
    ) -> some View {
        TerminalFloatingControlEdgeHandle(side: side, action: onShow)
            .matchedGeometryEffect(
                id: "floating-control-primary",
                in: controlMorphNamespace
            )
            .position(
                TerminalFloatingControlLayout.edgeHandleDragCenter(
                    for: side,
                    verticalFraction: preferences.verticalFraction,
                    translation: dragState.edgeTranslation,
                    containerSize: proxy.size,
                    safeAreaInsets: proxy.safeAreaInsets
                )
            )
            .highPriorityGesture(edgeHandleDragGesture(for: side, in: proxy))
    }

    @ViewBuilder
    private func groupedControl(
        placement: TerminalFloatingControlLayout.Placement,
        secondaryItems: [SecondaryControlItem]
    ) -> some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: TerminalFloatingControlLayout.buttonSpacing) {
                controlLayout(
                    placement: placement,
                    secondaryItems: secondaryItems
                )
            }
        } else {
            controlLayout(
                placement: placement,
                secondaryItems: secondaryItems
            )
        }
    }

    private func controlLayout(
        placement: TerminalFloatingControlLayout.Placement,
        secondaryItems: [SecondaryControlItem]
    ) -> some View {
        ZStack {
            mainControl(size: mainButtonSize)
                .position(placement.localCenter(for: placement.mainCenter))
                .accessibilitySortPriority(10)

            ForEach(secondaryItems) { item in
                let mainCenter = placement.localCenter(for: placement.mainCenter)
                let actionCenter = placement.localCenter(for: item.center)
                secondaryControl(
                    item.action,
                    size: TerminalFloatingControlLayout.radialSecondaryButtonSize,
                    glassElementID: .secondary(item.id)
                )
                .position(actionCenter)
                .accessibilitySortPriority(Double(9 - item.id.rawValue))
                .transition(
                    secondaryActionTransition(
                        from: actionCenter,
                        toward: mainCenter
                    )
                )
            }
        }
    }

    private func mainControl(size: CGFloat) -> some View {
        actionButton(
            mainControlPresentation,
            size: size,
            glassElementID: .primary
        )
            .matchedGeometryEffect(
                id: "floating-control-primary",
                in: controlMorphNamespace
            )
    }

    private var mainControlPresentation: TerminalFloatingInputControlPresentation {
        .main(
            for: phase,
            idleAction: idleActionLayout.primaryAction,
            terminalIsReady: terminalIsReady
        )
    }
}
#endif
