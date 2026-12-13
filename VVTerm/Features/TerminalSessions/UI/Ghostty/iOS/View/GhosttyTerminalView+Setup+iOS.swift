#if os(iOS)
import UIKit

nonisolated enum TerminalSurfaceGeometryUpdate: Equatable, Sendable {
    case apply
    case preserveCurrentGrid
}

nonisolated enum TerminalSurfaceGeometryPolicy {
    static func update(
        renderingIsPaused: Bool,
        preservesForegroundKeyboardGrid: Bool,
        currentSize: CGSize,
        proposedSize: CGSize
    ) -> TerminalSurfaceGeometryUpdate {
        if renderingIsPaused {
            return .preserveCurrentGrid
        }
        if preservesForegroundKeyboardGrid,
           abs(proposedSize.width - currentSize.width) < 0.5,
           proposedSize.height > currentSize.height + 0.5 {
            return .preserveCurrentGrid
        }
        return .apply
    }
}

extension GhosttyTerminalView {
    func configureTerminalView() {
        // The default guide collapses undocked/floating keyboards to the
        // bottom safe area. Track their real frame so stale docked geometry
        // can be rejected during floating/full transitions.
        keyboardLayoutGuide.followsUndockedKeyboard = true

        // Set content scale factor for retina rendering (important before surface
        // creation). Avoid UIScreen.main (stale instance risk on iOS 26); the
        // window's screen scale is applied again in didMoveToWindow.
        self.contentScaleFactor = max(UITraitCollection.current.displayScale, 1)

        setupSurface()
        terminalScrollView.terminalOwner = self
        terminalScrollView.frame = bounds
        addSubview(terminalScrollView)
        terminalScrollView.accessibilityElementsHidden = true
        addSubview(imeProxyTextView)
        terminalScrollView.synchronize()
        zoomIndicatorView.isHidden = true
        zoomIndicatorView.alpha = 0
        zoomIndicatorView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(zoomIndicatorView)
        NSLayoutConstraint.activate([
            zoomIndicatorView.centerXAnchor.constraint(equalTo: centerXAnchor),
            zoomIndicatorView.centerYAnchor.constraint(equalTo: centerYAnchor),
            zoomIndicatorView.widthAnchor.constraint(greaterThanOrEqualToConstant: TerminalZoomPresentation.indicatorMinimumWidth),
            zoomIndicatorView.heightAnchor.constraint(greaterThanOrEqualToConstant: TerminalZoomPresentation.indicatorMinimumHeight)
        ])
        nativeFindOverlay.frame = bounds
        addSubview(nativeFindOverlay)

        // Setup gesture recognizers with delegate for simultaneous recognition
        directTouchTapRecognizer.delegate = self
        pinchRecognizer.delegate = self
        directTouchTapRecognizer.require(toFail: nativeSelectionLongPressRecognizer)
        addGestureRecognizer(nativeSelectionLongPressRecognizer)
        imeProxyTextView.addGestureRecognizer(directTouchTapRecognizer)
        addGestureRecognizer(scrollRecognizer)
        addGestureRecognizer(pointerHoverRecognizer)
        addGestureRecognizer(pinchRecognizer)
        isUserInteractionEnabled = true

        setupNativeTextSelectionInteractions()
        setupNativeFindInteraction()
        let editMenuInteraction = UIEditMenuInteraction(delegate: self)
        addInteraction(editMenuInteraction)
        self.editMenuInteraction = editMenuInteraction

        setupConfigReloadObservation()
        setupInputModeObservation()
        registerColorSchemeObserver()
        setupHardwareKeyboardObservation()
    }

    func refreshVoiceAccessoryAction() {
        // Cleanup can run from deinit, when creating a weak reference to self is invalid.
        keyboardToolbar?.onVoice = !isShuttingDown && showsVoiceAccessoryButton ? { [weak self] in
            self?.onVoiceButtonTapped?(.panel)
        } : nil
    }

    @discardableResult
    func triggerVoiceInput(style: TerminalVoicePresentationState.RecordingStyle = .floatingControl) -> Bool {
        guard let onVoiceButtonTapped else { return false }
        onVoiceButtonTapped(style)
        return true
    }

    @discardableResult
    func sendReturnKey() -> Bool {
        guard canRouteTerminalInput else { return false }
        sendToolbarKey(.enter)
        return true
    }
}
#endif
