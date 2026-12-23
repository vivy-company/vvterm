//
//  GhosttyTerminalSurfaceLifecycle+iOS.swift
//  VVTerm
//
//  iOS Ghostty surface setup, drawing, and teardown.
//

#if os(iOS)
import OSLog
import UIKit

extension GhosttyTerminalView {
    func requestRender() {
        if isShuttingDown { return }
        if isPaused { return }
        guard surface?.unsafeCValue != nil else { return }
        guard bounds.width > 0 && bounds.height > 0 else { return }
        if usesNativeTouchSelection, nativeSelectionLifecycle.shouldRefreshSnapshot {
            refreshNativeSelectionSnapshot()
        }
        markIOSurfaceLayersForDisplay()
    }

    func scheduleCustomIORedraw() {
        guard useCustomIO else { return }
        guard !customIORedrawScheduled else { return }
        customIORedrawScheduled = true

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.customIORedrawScheduled = false
            guard !self.isShuttingDown, !self.isPaused else { return }
            guard let surface = self.surface?.unsafeCValue else { return }
            guard self.bounds.width > 0 && self.bounds.height > 0 else { return }

            self.updateContentScaleIfNeeded()
            self.configureIOSurfaceLayers(size: self.bounds.size)
            ghostty_surface_refresh(surface)
            ghostty_surface_draw(surface)
            self.markIOSurfaceLayersForDisplay()
            self.notifyKeyboardAvoidanceCursorRectIfNeeded()
        }
    }

    func cleanup() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        panePresentationOwner = nil
        cancelClipboardConfirmations()
        cancelTrackedHardwareInput()
        isPaused = true
        stopTerminalScrolling()
        terminalScrollView.delegate = nil
        terminalScrollView.terminalOwner = nil
        stopSelectionAutoscroll()
        zoomIndicatorHideWorkItem?.cancel()
        zoomIndicatorHideWorkItem = nil

        // Remove config reload observer
        if let observer = configReloadObserver {
            NotificationCenter.default.removeObserver(observer)
            configReloadObserver = nil
        }
        if let observer = inputModeObserver {
            NotificationCenter.default.removeObserver(observer)
            inputModeObserver = nil
        }
        removeHardwareKeyboardObservers()

        // Clear all callbacks first to prevent any further interactions
        onReady = nil
        onOpenLink = nil
        onProcessExit = nil
        onTitleChange = nil
        onPwdChange = nil
        onProgressReport = nil
        terminalNotificationContext = nil
        onResize = nil
        onKeyboardAvoidanceCursorRectChange = nil
        onKeyboardAvoidanceAccessoryFrameChange = nil
        onZoomAction = nil
        onPaneKeyboardShortcut = nil
        #if DEBUG
        keyboardAvoidancePreservesTerminalSize = false
        #endif
        onWindowAttachmentChange = nil
        onTerminalDirectTouch = nil
        onHardwareKeyboardAttachmentChange = nil
        onKeyboardAccessoryHideRequested = nil
        onFindNavigatorVisibilityChange = nil
        onVoiceButtonTapped = nil
        onAttachmentButtonTapped = nil
        richPasteInterceptor = nil
        writeCallback = nil
        if #available(iOS 17.0, *), let nativeSelectionDisplay {
            imeProxyTextView.removeInteraction(nativeSelectionDisplay)
            imeProxyTextView.removeGestureRecognizer(nativeSelectionHandlePanRecognizer)
        }
        if let nativeTextInteraction {
            imeProxyTextView.removeInteraction(nativeTextInteraction)
            self.nativeTextInteraction = nil
        }
        imeProxyTextView.inputDelegate = nil
        imeProxyTextView.terminalOwner = nil
        _ = imeProxyTextView.resignFirstResponder()
        keyboardToolbar = nil
        if let nativeFindInteraction {
            if nativeFindInteraction.isFindNavigatorVisible {
                nativeFindInteraction.dismissFindNavigator()
            }
            removeInteraction(nativeFindInteraction)
            self.nativeFindInteraction = nil
        }
        nativeFindSession = nil
        freeNativeSelectionDragAnchor()
        nativeSelectionLifecycle.cancel()
        freeNativeSelectionSnapshot()
        nativeSelectionSnapshot = .empty
        if let editMenuInteraction {
            editMenuInteraction.dismissMenu()
            removeInteraction(editMenuInteraction)
            self.editMenuInteraction = nil
        }
        terminalTitleEditor?.dismiss(animated: false)
        terminalTitleEditor = nil
        terminalContextMenuActions = nil

        // Stop rendering/input callbacks and mark the surface as not visible.
        if let cSurface = surface?.unsafeCValue {
            ghostty_surface_set_write_callback(cSurface, nil, nil)
            setSurfaceFocus(false)
            ghostty_surface_set_occlusion(cSurface, false)
        }

        // Unregister surface from app wrapper synchronously
        if let wrapper = ghosttyAppWrapper, let ref = surfaceReference {
            wrapper.unregisterSurface(ref)
        }
        surfaceReference = nil

        releaseTerminalSurface()
    }

    /// Pause rendering and input without destroying the surface.
    var isRenderingPaused: Bool {
        isPaused
    }

    func pauseRendering(preservingForegroundKeyboardGrid: Bool = false) {
        guard !isShuttingDown else { return }
        cancelTrackedHardwareInput()
        if preservingForegroundKeyboardGrid {
            preservesForegroundKeyboardGrid = true
        }
        stopTerminalScrolling()
        isPaused = true

        if let surface = surface?.unsafeCValue {
            setSurfaceFocus(false)
            ghostty_surface_set_occlusion(surface, false)
        }
    }

    /// Resume rendering/input after a pause.
    func resumeRendering() {
        guard !isShuttingDown else { return }
        isPaused = false
        updateNativeSelectionDisplay()

        if let surface = surface?.unsafeCValue {
            ghostty_surface_set_occlusion(surface, true)
            // Pausing explicitly clears Ghostty's focus without resigning the
            // UIKit text-input owner. Restore that live ownership on resume;
            // the native Find navigator keeps its own responder and must not
            // make the terminal report focus.
            setSurfaceFocus(isTerminalTextInputActive && !isFindNavigatorActive)
        }

        if preservesForegroundKeyboardGrid {
            // The software keyboard temporarily leaves the layout while the
            // app is backgrounded. Keep the last terminal grid until UIKit
            // restores its final foreground geometry instead of sending an
            // intermediate full-height PTY resize to an idle Mosh session.
            redrawPreservingSurfaceSize()
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isPaused else { return }
                self.redrawPreservingSurfaceSize()
            }
        } else {
            sizeDidChange(bounds.size)
            requestRender()
        }
    }

    private func redrawPreservingSurfaceSize() {
        guard !isShuttingDown, !isPaused else { return }
        guard let surface = surface?.unsafeCValue else { return }
        let surfaceSize = renderedSurfaceSize
        guard surfaceSize.width > 0, surfaceSize.height > 0 else { return }

        updateContentScaleIfNeeded()
        configureIOSurfaceLayers(size: surfaceSize)
        ghostty_surface_refresh(surface)
        ghostty_surface_draw(surface)
        markIOSurfaceLayersForDisplay()
        requestRender()
    }

    func setSurfaceFocus(_ isFocused: Bool) {
        guard let surface = surface?.unsafeCValue else { return }
        ghostty_surface_set_focus(surface, isFocused)
        #if DEBUG
        keyboardUITestSurfaceFocused = isFocused
        #endif
    }

    // MARK: - Setup

    /// Create and configure the Ghostty surface
    func setupConfigReloadObservation() {
        configReloadObserver = NotificationCenter.default.addObserver(
            forName: Ghostty.configDidReloadNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            Task { @MainActor [weak self] in
                self?.requestRender()
            }
        }
    }
}
#endif
