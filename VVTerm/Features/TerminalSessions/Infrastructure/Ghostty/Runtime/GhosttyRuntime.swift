//
//  GhosttyRuntime.swift
//  VVTerm
//
//  Ghostty runtime lifecycle owner
//

import Foundation
import Combine
import OSLog

/// Owns the native Ghostty application lifecycle.
@MainActor
final class GhosttyRuntime: ObservableObject {
    enum Readiness: String {
        case idle, loading, error, ready, stopped
    }

    enum RuntimeState {
        case idle
        case loading
        case failed
        case ready(
            app: ghostty_app_t,
            callbackContext: Ghostty.CallbackContext<GhosttyRuntime>
        )
        case stopped

        var app: ghostty_app_t? {
            guard case .ready(let app, _) = self else { return nil }
            return app
        }

        var readiness: Readiness {
            switch self {
            case .idle:
                return .idle
            case .loading:
                return .loading
            case .failed:
                return .error
            case .ready:
                return .ready
            case .stopped:
                return .stopped
            }
        }
    }

    // MARK: - Runtime State

    /// The ghostty app instance
    var app: ghostty_app_t? { runtimeState.app }

    /// Readiness state
    var readiness: Readiness { runtimeState.readiness }

    @Published private(set) var runtimeState: RuntimeState = .idle

    /// Resolved appearance supplied by the terminal appearance owner.
    var appearanceSnapshot: TerminalAppearanceSnapshot

    /// Terminal settings supplied by the app composition root.
    var configuration: Ghostty.RuntimeConfiguration
    let notificationClient: (any TerminalNotificationSending)?

    /// Track active surfaces for config propagation
    var activeSurfaces: [Ghostty.SurfaceReference] = []
    var surfaceConfigCache: [Double: ghostty_config_t] = [:]

    // MARK: - Initialization

    convenience init(
        appearance: TerminalAppearanceSnapshot = .fallback,
        autoStart: Bool = true
    ) {
        self.init(
            configuration: .defaultValue,
            appearance: appearance,
            autoStart: autoStart
        )
    }

    init(
        configuration: Ghostty.RuntimeConfiguration,
        notificationClient: (any TerminalNotificationSending)? = nil,
        appearance: TerminalAppearanceSnapshot = .fallback,
        autoStart: Bool = true
    ) {
        self.configuration = configuration
        self.notificationClient = notificationClient
        appearanceSnapshot = appearance
        if autoStart {
            startIfNeeded()
        }
    }

    func startIfNeeded(appearance: TerminalAppearanceSnapshot? = nil) {
        if let appearance {
            applyAppearance(appearance)
        }
        guard case .idle = runtimeState else { return }
        runtimeState = .loading
        start()
    }

    private func start() {
        ensureProcessEnvironment()

        // CRITICAL: Initialize libghostty first
        let initResult = ghostty_init(0, nil)
        if initResult != GHOSTTY_SUCCESS {
            Ghostty.logger.critical("ghostty_init failed with code: \(initResult)")
            runtimeState = .failed
            return
        }

        // iPhone touch selection now owns copy explicitly, so don't let
        // Ghostty mirror selection changes into the pasteboard on iOS.
        #if os(iOS)
        let supportsSelectionClipboard = false
        #else
        let supportsSelectionClipboard = true
        #endif

        // Create runtime config with callbacks
        let callbackContext = Ghostty.CallbackContext(owner: self)
        var runtime_cfg = Self.makeRuntimeConfiguration(
            userdata: callbackContext.userdata,
            supportsSelectionClipboard: supportsSelectionClipboard
        )

        // Create config and load VVTerm terminal settings
        guard let config = ghostty_config_new() else {
            Ghostty.logger.critical("ghostty_config_new failed")
            callbackContext.invalidate()
            runtimeState = .failed
            return
        }

        // Load config from settings
        loadConfigIntoGhostty(config)

        // Finalize config (required before use)
        ghostty_config_finalize(config)

        // Create the ghostty app
        guard let app = ghostty_app_new(&runtime_cfg, config) else {
            Ghostty.logger.critical("ghostty_app_new failed")
            ghostty_config_free(config)
            callbackContext.invalidate()
            runtimeState = .failed
            return
        }

        // Free config after app creation (app clones it)
        ghostty_config_free(config)

        runtimeState = .ready(
            app: app,
            callbackContext: callbackContext
        )

        Ghostty.logger.info("Ghostty app initialized successfully")
    }

    private func ensureProcessEnvironment() {
        #if os(iOS)
        let homeDirectory = NSHomeDirectory()
        if !homeDirectory.isEmpty {
            if let currentHome = getenv("HOME"), !String(cString: currentHome).isEmpty {
                // Keep the system-provided value when it exists.
            } else {
                setenv("HOME", homeDirectory, 1)
            }
        }

        let temporaryDirectory = NSTemporaryDirectory()
        if !temporaryDirectory.isEmpty {
            if let currentTemporaryDirectory = getenv("TMPDIR"),
               !String(cString: currentTemporaryDirectory).isEmpty {
                // Keep the system-provided value when it exists.
            } else {
                setenv("TMPDIR", temporaryDirectory, 1)
            }
        }
        #endif
    }

    deinit {
        // Native app cleanup is explicit because its surfaces must be freed first.
    }

    // MARK: - App Operations

    /// Clean up the ghostty app resources
    func cleanup() {
        clearSurfaceConfigCache()
        guard case .ready(let app, let callbackContext) = runtimeState else { return }
        callbackContext.invalidate()
        ghostty_app_free(app)
        runtimeState = .stopped
    }

    func appTick() {
        guard let app = self.app else { return }
        ghostty_app_tick(app)
    }

    /// Register a surface for config update tracking
    /// Returns the surface reference that should be stored by the view
    @discardableResult
    func registerSurface(_ surface: ghostty_surface_t, terminalView: GhosttyTerminalView) -> Ghostty.SurfaceReference {
        removeReleasedSurfaceReferences()
        let ref = Ghostty.SurfaceReference(surface, terminalView: terminalView)
        activeSurfaces.append(ref)
        return ref
    }

    /// Unregister a surface when it's being deallocated
    func unregisterSurface(_ ref: Ghostty.SurfaceReference) {
        activeSurfaces.removeAll { $0 === ref || $0.terminalView == nil }
    }

    func terminalView(for surface: ghostty_surface_t) -> GhosttyTerminalView? {
        removeReleasedSurfaceReferences()
        return activeSurfaces.first { $0.surface == surface }?.terminalView
    }

    func activeSurfaceCount() -> Int {
        removeReleasedSurfaceReferences()
        return activeSurfaces.count
    }
}
