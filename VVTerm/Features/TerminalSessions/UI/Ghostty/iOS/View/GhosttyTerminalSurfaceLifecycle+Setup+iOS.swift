#if os(iOS)
import OSLog
import UIKit

extension GhosttyTerminalView {
    func setupSurface() {
        guard let app = ghosttyApp else {
            Self.logger.error("Cannot create surface: ghostty_app_t is nil")
            return
        }

        let callbackContext = Ghostty.CallbackContext(owner: self)
        guard let cSurface = renderingSetup.setupSurface(
            view: self,
            ghosttyApp: app,
            callbackContext: callbackContext,
            worktreePath: worktreePath,
            initialBounds: bounds,
            paneId: paneId,
            command: initialCommand,
            useCustomIO: useCustomIO
        ) else {
            callbackContext.invalidate()
            return
        }

        // CRITICAL: Configure the IOSurfaceLayer that Ghostty just added as a sublayer.
        // Ghostty's Metal renderer on iOS adds IOSurfaceLayer as a sublayer but doesn't
        // set its frame/contentsScale - we must do it here immediately after creation.
        // Without this, setSurfaceCallback will discard all frames due to size mismatch.
        configureIOSurfaceLayers(size: bounds.size)

        // Wrap in Swift Surface class
        self.surface = Ghostty.Surface(
            cSurface: cSurface,
            callbackContext: callbackContext
        )
        configureTerminalOutputRuntime()

        // Register surface with app wrapper for config update tracking
        if let wrapper = ghosttyAppWrapper {
            self.surfaceReference = wrapper.registerSurface(cSurface, terminalView: self)
        }

        Self.logger.info("Ghostty surface created, sublayers: \(self.layer.sublayers?.count ?? 0)")
    }

    // MARK: - Size Change Handling (matches official Ghostty iOS pattern)

    /// Notify Ghostty of size changes. This method follows the official Ghostty iOS implementation.
    /// It sets content scale BEFORE size, using the contentScaleFactor.
    /// NOTE: On iOS, we must also configure the IOSurfaceLayer's frame/contentsScale in layoutSubviews
    /// and didMoveToWindow because Ghostty adds it as a sublayer that doesn't auto-resize.
    /// Without proper sublayer configuration, Ghostty's setSurfaceCallback will discard all frames.
    func sizeDidChange(_ size: CGSize) {
        if isShuttingDown { return }
        let currentSurfaceSize = renderedSurfaceSize
        guard TerminalSurfaceGeometryPolicy.update(
            renderingIsPaused: isPaused,
            preservesForegroundKeyboardGrid: preservesForegroundKeyboardGrid,
            currentSize: currentSurfaceSize,
            proposedSize: size
        ) == .apply else {
            return
        }
        preservesForegroundKeyboardGrid = false
        guard let surface = surface?.unsafeCValue else { return }
        let surfaceSize = size
        updateContentScaleIfNeeded()
        let scale = self.contentScaleFactor
        guard let ghosttySize = TerminalGeometryConversion.ghosttySurfaceSize(
            width: surfaceSize.width * scale,
            height: surfaceSize.height * scale
        ) else {
            return
        }

        configureIOSurfaceLayers(size: surfaceSize)

        let pixelSize = CGSize(
            width: CGFloat(ghosttySize.width),
            height: CGFloat(ghosttySize.height)
        )

        let sizeChanged = pixelSize != lastPixelSize || scale != lastContentScale
        if sizeChanged {
            lastPixelSize = pixelSize
            lastContentScale = scale

            ghostty_surface_set_content_scale(surface, scale, scale)
            ghostty_surface_set_size(surface, ghosttySize.width, ghosttySize.height)
            reportGridResizeIfNeeded()
        }

        if !isPaused {
            ghostty_surface_refresh(surface)
            ghostty_surface_draw(surface)
            notifyKeyboardAvoidanceCursorRectIfNeeded()
            if usesNativeTouchSelection {
                refreshNativeSelectionSnapshot()
            }
            markIOSurfaceLayersForDisplay()
        }

        if !didSignalReady {
            didSignalReady = true
            DispatchQueue.main.async { [weak self] in
                self?.onReady?()
            }
        }
    }

    func applyPresentationOverrides(_ presentationOverrides: TerminalPresentationOverrides) {
        surfacePresentationOverrides = presentationOverrides

        guard let surface = surface?.unsafeCValue else { return }
        ghosttyAppWrapper?.updateSurfaceConfig(surface, presentationOverrides: presentationOverrides)
        lastPixelSize = .zero
        sizeDidChange(bounds.size)
        requestRender()
    }

    private func reportGridResizeIfNeeded() {
        guard let size = terminalSize() else { return }
        let cols = Int(size.columns)
        let rows = Int(size.rows)
        guard cols > 0, rows > 0, lastReportedGrid != (cols, rows) else { return }
        lastReportedGrid = (cols, rows)
        #if DEBUG
        keyboardUITestGridResizeCount += 1
        #endif
        logKeyboardLifecycle("surface.resize", detail: "pixels=\(lastPixelSize) cols=\(cols) rows=\(rows)")
        onResize?(cols, rows)
    }

    // MARK: - Process Lifecycle

    /// Check if the terminal process has exited
    var processExited: Bool {
        guard let surface = surface?.unsafeCValue else { return true }
        return ghostty_surface_process_exited(surface)
    }

    /// Check if closing this terminal needs confirmation
    var needsConfirmQuit: Bool {
        guard let surface = surface else { return false }
        return surface.needsConfirmQuit
    }

    /// Get current terminal grid size
    func terminalSize() -> Ghostty.Surface.TerminalSize? {
        guard let surface = surface else { return nil }
        return surface.terminalSize()
    }

    /// Force the terminal surface to refresh/redraw
    func forceRefresh() {
        if isShuttingDown { return }
        if isPaused { return }
        guard let surface = surface?.unsafeCValue else { return }
        guard bounds.width > 0 && bounds.height > 0 else { return }

        updateContentScaleIfNeeded()
        configureIOSurfaceLayers(size: bounds.size)

        // Set scale and size
        let scale = self.contentScaleFactor
        guard let ghosttySize = TerminalGeometryConversion.ghosttySurfaceSize(
            width: bounds.width * scale,
            height: bounds.height * scale
        ) else {
            return
        }
        lastPixelSize = CGSize(
            width: CGFloat(ghosttySize.width),
            height: CGFloat(ghosttySize.height)
        )
        lastContentScale = scale
        ghostty_surface_set_content_scale(surface, scale, scale)
        ghostty_surface_set_size(surface, ghosttySize.width, ghosttySize.height)
        if window != nil {
            ghostty_surface_set_occlusion(surface, true)
        }

        ghostty_surface_refresh(surface)
        ghostty_surface_draw(surface)
        markIOSurfaceLayersForDisplay()
        requestRender()
    }

    /// Reset Ghostty's terminal state before binding a fresh remote shell to a reused surface.
    func resetTerminalForReconnect() {
        guard !isShuttingDown else { return }
        _ = surface?.perform(action: "reset")
        forceRefresh()
    }

    func updateReadonlyState(_ isReadonly: Bool) {
        readonly = isReadonly
    }

    func configureIOSurfaceLayers() {
        configureIOSurfaceLayers(size: nil)
    }

    func configureIOSurfaceLayers(size: CGSize?) {
        let scale = self.contentScaleFactor
        guard let sublayers = layer.sublayers else { return }
        let targetBounds = size.map { CGRect(origin: .zero, size: $0) } ?? bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for sublayer in sublayers {
            guard isGhosttySurfaceLayer(sublayer) else { continue }
            sublayer.frame = targetBounds
            sublayer.contentsScale = scale
        }
        CATransaction.commit()
    }

    func markIOSurfaceLayersForDisplay() {
        layer.setNeedsDisplay()
        layer.sublayers?.forEach { sublayer in
            guard isGhosttySurfaceLayer(sublayer) else { return }
            sublayer.setNeedsDisplay()
        }
    }

    private func isGhosttySurfaceLayer(_ layer: CALayer) -> Bool {
        !subviews.contains { subview in
            subview.layer === layer
        }
    }

    func updateContentScaleIfNeeded() {
        let targetScale = window?.screen.scale ?? max(traitCollection.displayScale, 1)
        if contentScaleFactor != targetScale {
            contentScaleFactor = targetScale
        }
    }

    // MARK: - Custom I/O API (for SSH clients)

    @discardableResult
    func receiveTerminalOutput(_ data: Data) async -> Bool {
        guard !isShuttingDown, let terminalOutputRuntime else { return false }
        guard await terminalOutputRuntime.write(data) else { return false }
        guard !isShuttingDown else { return false }
        scheduleCustomIORedraw()
        requestRender()
        return true
    }

    /// Setup the write callback to capture keyboard input
    func setupWriteCallback() {
        guard let surface = surface?.unsafeCValue else { return }
        guard let userdata = ghostty_surface_userdata(surface) else { return }

        ghostty_surface_set_write_callback(
            surface,
            ghosttyTerminalWriteCallback,
            userdata
        )
    }

}

#endif
