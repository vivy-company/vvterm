#if os(iOS)
import SwiftUI

extension TerminalFloatingInputControl {
    func secondaryControl(
        _ action: SecondaryAction,
        size: CGFloat,
        glassElementID: GlassElementID
    ) -> some View {
        actionButton(
            secondaryPresentation(for: action),
            size: size,
            glassElementID: glassElementID
        )
    }

    private func secondaryPresentation(
        for action: SecondaryAction
    ) -> TerminalFloatingInputControlPresentation {
        switch action {
        case .configured(let configuredAction):
            .configured(
                configuredAction,
                isPrimary: false,
                terminalIsReady: terminalIsReady
            )
        case .cancelVoice:
            .cancelVoice
        }
    }

    @ViewBuilder
    func actionButton(
        _ presentation: TerminalFloatingInputControlPresentation,
        size: CGFloat,
        glassElementID: GlassElementID
    ) -> some View {
        let button = TerminalFloatingControlButton(
            content: presentation.content,
            accessibilityLabel: presentation.accessibilityLabel,
            accessibilityIdentifier: presentation.accessibilityIdentifier,
            size: size,
            tint: presentation.tint.color,
            isEnabled: presentation.isEnabled,
            isInteractive: presentation.isInteractive,
            isRepeatable: presentation.isRepeatable,
            suppressesTap: dragState.isDraggingControl,
            action: { perform(presentation.intent) }
        )

        if #available(iOS 26, *) {
            button
                .glassEffectID(glassElementID, in: controlMorphNamespace)
                .glassEffectTransition(.matchedGeometry)
        } else {
            button
        }
    }

    func secondaryControlItems(
        actions: [SecondaryAction],
        centers: [CGPoint]
    ) -> [SecondaryControlItem] {
        zip(SecondarySlot.allCases, zip(actions, centers)).map { slot, value in
            SecondaryControlItem(
                id: slot,
                action: value.0,
                center: value.1
            )
        }
    }

    private func perform(_ intent: TerminalFloatingInputControlPresentation.Intent) {
        switch intent {
        case .none:
            break
        case .toggleVoice:
            onVoiceToggle()
        case .cancelVoice:
            onCancelVoice()
        case .showKeyboard:
            onShowKeyboard()
        case .sendReturn:
            onSendReturn()
        case .system(let action):
            onSystemAction(action)
        }
    }

    func secondaryActionTransition(
        from center: CGPoint,
        toward mainCenter: CGPoint
    ) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .offset(
            x: mainCenter.x - center.x,
            y: mainCenter.y - center.y
        )
        .combined(with: .scale(scale: 0.46))
        .combined(with: .opacity)
    }

    func anchorBounds(in proxy: GeometryProxy) -> CGRect {
        TerminalFloatingControlLayout.anchorBounds(
            containerSize: proxy.size,
            safeAreaInsets: proxy.safeAreaInsets,
            mainButtonSize: mainButtonSize
        )
    }

    func displayedAnchor(
        from storedAnchor: CGPoint,
        bounds: CGRect,
        in proxy: GeometryProxy
    ) -> CGPoint {
        let translation = dragState.controlTranslation
        let proposedCenter = CGPoint(
            x: storedAnchor.x + translation.width,
            y: storedAnchor.y + translation.height
        )
        return draggableCenter(proposedCenter, bounds: bounds, in: proxy)
    }

    private func draggableCenter(
        _ proposedCenter: CGPoint,
        bounds: CGRect,
        in proxy: GeometryProxy
    ) -> CGPoint {
        guard dragState.isDraggingControl, phase.allowsHiding else {
            return TerminalFloatingControlLayout.clampedCenter(
                proposedCenter,
                in: bounds
            )
        }
        return TerminalFloatingControlLayout.edgeDragCenter(
            proposedCenter,
            containerSize: proxy.size,
            safeAreaInsets: proxy.safeAreaInsets,
            anchorBounds: bounds
        )
    }

    func controlDragGesture(
        in proxy: GeometryProxy,
        from storedAnchor: CGPoint
    ) -> some Gesture {
        DragGesture(minimumDistance: controlDragMinimumDistance, coordinateSpace: .global)
            .onChanged { value in
                let bounds = anchorBounds(in: proxy)
                let proposedCenter = CGPoint(
                    x: storedAnchor.x + value.translation.width,
                    y: storedAnchor.y + value.translation.height
                )
                let center = phase.allowsHiding
                    ? TerminalFloatingControlLayout.edgeDragCenter(
                        proposedCenter,
                        containerSize: proxy.size,
                        safeAreaInsets: proxy.safeAreaInsets,
                        anchorBounds: bounds
                    )
                    : TerminalFloatingControlLayout.clampedCenter(
                        proposedCenter,
                        in: bounds
                    )
                let nextState = DragState.control(
                    CGSize(
                        width: center.x - storedAnchor.x,
                        height: center.y - storedAnchor.y
                    )
                )
                if dragState != nextState {
                    dragState = nextState
                }
            }
            .onEnded { value in
                let bounds = anchorBounds(in: proxy)
                let proposedCenter = CGPoint(
                    x: storedAnchor.x + value.translation.width,
                    y: storedAnchor.y + value.translation.height
                )
                let predictedEndCenter = CGPoint(
                    x: storedAnchor.x + value.predictedEndTranslation.width,
                    y: storedAnchor.y + value.predictedEndTranslation.height
                )
                let center = TerminalFloatingControlLayout.clampedCenter(
                    proposedCenter,
                    in: bounds
                )
                let position = TerminalFloatingControlLayout.normalizedPosition(
                    for: center,
                    in: bounds
                )
                if phase.allowsHiding,
                   let side = TerminalFloatingControlLayout.hiddenSide(
                       for: proposedCenter,
                       predictedEndCenter: predictedEndCenter,
                       containerSize: proxy.size,
                       safeAreaInsets: proxy.safeAreaInsets
                   ) {
                    onHide(side, position.verticalFraction)
                } else {
                    onMove(position.horizontalFraction, position.verticalFraction)
                }
                DispatchQueue.main.async {
                    dragState = .idle
                }
            }
    }

    func edgeHandleDragGesture(
        for side: TerminalFloatingControlPreferences.HiddenSide,
        in proxy: GeometryProxy
    ) -> some Gesture {
        DragGesture(minimumDistance: edgeDragMinimumDistance, coordinateSpace: .global)
            .onChanged { value in
                let nextState = DragState.edge(value.translation)
                if dragState != nextState {
                    dragState = nextState
                }
            }
            .onEnded { value in
                switch TerminalFloatingControlLayout.edgeHandleRelease(
                    for: side,
                    verticalFraction: preferences.verticalFraction,
                    translation: value.translation,
                    predictedEndTranslation: value.predictedEndTranslation,
                    style: style,
                    containerSize: proxy.size,
                    safeAreaInsets: proxy.safeAreaInsets
                ) {
                case .hidden(let verticalFraction):
                    onHide(side, verticalFraction)
                case .visible(let position):
                    onMove(position.horizontalFraction, position.verticalFraction)
                }
                DispatchQueue.main.async {
                    dragState = .idle
                }
            }
    }

    func hideOnSide(_ side: TerminalFloatingControlPreferences.HiddenSide) {
        guard phase.allowsHiding else { return }
        onHide(
            side,
            TerminalFloatingControlLayout.normalizedFraction(
                preferences.verticalFraction,
                fallback: TerminalFloatingControlPreferences.defaultVerticalFraction
            )
        )
    }

    func moveHorizontally(by amount: Double) {
        let horizontalFraction = TerminalFloatingControlLayout.normalizedFraction(
            preferences.horizontalFraction,
            fallback: TerminalFloatingControlPreferences.defaultHorizontalFraction
        )
        onMove(
            min(max(horizontalFraction + amount, 0), 1),
            TerminalFloatingControlLayout.normalizedFraction(
                preferences.verticalFraction,
                fallback: TerminalFloatingControlPreferences.defaultVerticalFraction
            )
        )
    }

    func moveVertically(by amount: Double) {
        let verticalFraction = TerminalFloatingControlLayout.normalizedFraction(
            preferences.verticalFraction,
            fallback: TerminalFloatingControlPreferences.defaultVerticalFraction
        )
        onMove(
            TerminalFloatingControlLayout.normalizedFraction(
                preferences.horizontalFraction,
                fallback: TerminalFloatingControlPreferences.defaultHorizontalFraction
            ),
            min(max(verticalFraction + amount, 0), 1)
        )
    }

    func voiceStatus(
        in proxy: GeometryProxy,
        controlFrame: CGRect
    ) -> some View {
        let panelWidth = TerminalFloatingControlLayout.voiceStatusWidth(
            containerSize: proxy.size,
            safeAreaInsets: proxy.safeAreaInsets
        )
        return TerminalFloatingVoiceStatus(
            phase: phase,
            audioService: audioService
        )
        .frame(width: panelWidth, alignment: .leading)
        .position(
            TerminalFloatingControlLayout.voiceStatusCenter(
                controlFrame: controlFrame,
                panelWidth: panelWidth,
                containerSize: proxy.size,
                safeAreaInsets: proxy.safeAreaInsets
            )
        )
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
    }
}

struct FloatingControlHideAccessibility: ViewModifier {
    let isEnabled: Bool
    let onHideLeft: () -> Void
    let onHideRight: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .accessibilityHint(
                    "Drag past the left or right edge to hide the controls."
                )
                .accessibilityAction(named: Text("Hide on Left"), onHideLeft)
                .accessibilityAction(named: Text("Hide on Right"), onHideRight)
        } else {
            content
        }
    }
}
#endif
