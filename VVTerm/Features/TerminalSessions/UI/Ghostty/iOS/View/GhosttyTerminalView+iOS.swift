//
//  GhosttyTerminalView+iOS.swift
//  VVTerm
//
//  iOS UIView implementation for Ghostty terminal rendering
//

#if os(iOS)
import UIKit
import Metal
import OSLog
import os
import SwiftUI
import IOSurface
import CoreImage

/// UIView that embeds a Ghostty terminal surface with Metal rendering
///
/// This view handles:
/// - Metal layer setup for terminal rendering (Ghostty handles this internally)
/// - Touch and keyboard input
/// - Surface lifecycle management
@MainActor
class GhosttyTerminalView: UIView {
    static let textInputContextID = "app.vivy.VVTerm.GhosttyTerminalView"
    // MARK: - Properties

    var ghosttyApp: ghostty_app_t?
    weak var ghosttyAppWrapper: GhosttyRuntime?
    internal var surface: Ghostty.Surface?
    var terminalOutputRuntime: GhosttyTerminalOutputRuntime?
    var surfaceReference: Ghostty.SurfaceReference?
    let worktreePath: String
    let paneId: String?
    let initialCommand: String?
    let useCustomIO: Bool
    var terminalAccessoryInputSnapshot: TerminalAccessoryInputSnapshot
    var keyboardToolbar: TerminalInputAccessoryView?

    /// Callback invoked when the terminal process exits
    var onProcessExit: (() -> Void)?

    /// Callback invoked when the terminal title changes
    var onTitleChange: ((String) -> Void)?

    /// Callback invoked when the terminal reports working directory changes (OSC 7)
    var onPwdChange: ((String) -> Void)?

    /// Callback when the surface has produced its first layout/draw (used to hide loading UI)
    var onReady: (() -> Void)?
    var onOpenLink: ((URL) -> Void)?

    /// Callback invoked when the terminal grid changes (cols, rows).
    /// In custom I/O mode (SSH), the embedder should send a window-change.
    var onResize: ((Int, Int) -> Void)?

    /// Optional UI-layer observer used by the opt-in keyboard viewport policy.
    /// It is called only when the rendered cursor rect changes.
    var onKeyboardAvoidanceCursorRectChange: ((CGRect) -> Void)?
    /// Reports input-accessory host movement independently of software-keyboard
    /// geometry. Floating iPad keyboards can leave this view docked at the
    /// bottom of the screen.
    var onKeyboardAvoidanceAccessoryFrameChange: (() -> Void)?
    var lastKeyboardAvoidanceAccessoryFrame: CGRect?
    #if DEBUG
    var keyboardAvoidancePreservesTerminalSize = false
    #endif

    /// Callback invoked when a pinch gesture requests terminal pane zoom.
    var onZoomAction: ((TerminalZoomAction) -> TerminalZoomResult?)?

    /// App-owned pane actions invoked by local iPad keyboard shortcuts.
    var onPaneKeyboardShortcut: ((TerminalSplitCommand) -> Void)?

    /// Per-surface presentation overrides used to preserve pane zoom across global config reloads.
    var surfacePresentationOverrides: TerminalPresentationOverrides = .empty

    var terminalNotificationContext: TerminalNotificationContext?

    /// The SwiftUI coordinator that currently presents this retained terminal.
    weak var panePresentationOwner: TerminalPaneConnectionCoordinator?

    /// Callback for OSC 9;4 progress reports.
    var onProgressReport: ((GhosttyProgressState, Int?) -> Void)?

    /// Callback invoked when a terminal voice input control is tapped.
    var onAttachmentButtonTapped: ((TerminalComposerStore.AttachmentSource) -> Void)? {
        didSet { keyboardToolbar?.onAttachment = onAttachmentButtonTapped }
    }

    var onVoiceButtonTapped: ((TerminalVoicePresentationState.RecordingStyle) -> Void)? {
        didSet {
            refreshVoiceAccessoryAction()
        }
    }

    /// Controls only the keyboard accessory button. Other voice entry points
    /// keep the callback available so they can also stop active recording.
    var showsVoiceAccessoryButton = false {
        didSet {
            refreshVoiceAccessoryAction()
        }
    }

    /// Optional app-level paste interceptor used for rich clipboard routing.
    var richPasteInterceptor: ((GhosttyTerminalView) -> Bool)?

    /// Callback invoked when custom terminal I/O emits user input.
    var writeCallback: ((Data) -> Void)?

    /// Optional pane/session actions exposed in the iPad pointer contextual menu.
    var terminalContextMenuActions: TerminalContextMenuActions?

    var didSignalReady = false
    var readonly = false
    nonisolated let linkHoverState = OSAllocatedUnfairLock(initialState: false)
    let clipboardConfirmationQueue = TerminalClipboardConfirmationQueue()
    var presentedClipboardConfirmation: UIAlertController?
    var clipboardConfirmationRetryWorkItem: DispatchWorkItem?
    var clipboardConfirmationRetryCount = 0

    /// Prevent rendering when the view is offscreen or being torn down.
    var isShuttingDown = false
    var isPaused = false
    var preservesForegroundKeyboardGrid = false
    #if DEBUG
    var keyboardUITestSurfaceFocused = false
    var keyboardUITestGridResizeCount = 0
    #endif
    var customIORedrawScheduled = false
    var keyRepeatTimer: DispatchSourceTimer?
    var hardwareKeyRepeatState = TerminalHardwareKeyRepeatState<Ghostty.Input.KeyEvent>()
    #if DEBUG
    var keyboardUITestUsesManualHardwareKeyRepeatClock = false
    #endif

    /// Track last surface size in pixels to avoid redundant resize/draw work.
    var lastPixelSize: CGSize = .zero
    var lastContentScale: CGFloat = 0
    var lastReportedGrid: (cols: Int, rows: Int) = (0, 0)

    var currentTerminalGridSize: (cols: Int, rows: Int)? {
        guard let size = terminalSize() else { return nil }
        let cols = Int(size.columns)
        let rows = Int(size.rows)
        guard cols > 0, rows > 0 else { return nil }
        return (cols, rows)
    }

    var currentTerminalPixelSize: TerminalPixelSize? {
        TerminalPixelSize(size: lastPixelSize)
    }
    var lastKeyboardAvoidanceCursorRect: CGRect?
    /// Cell size in points for row-to-pixel conversion
    var cellSize: CGSize = .zero

    /// Current scrollbar state from Ghostty core
    var scrollbar: Ghostty.Action.Scrollbar?

    static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.vivy.vvterm", category: "GhosttyTerminal")

    var isPinchingTerminalZoom = false
    var pinchReferenceScale: CGFloat = 1
    let zoomIndicatorView = TerminalZoomIndicatorView()
    var zoomIndicatorHideWorkItem: DispatchWorkItem?
    var isPublishingNativeSelectionSnapshot = false
    var nativeSelectionSnapshotHandle: ghostty_selection_snapshot_t?
    var nativeSelectionSnapshot = TerminalNativeTextSnapshot.empty
    var nativeSelectionLifecycle = TerminalNativeSelectionLifecycle()
    var nativeSelectionDragAnchor: ghostty_selection_anchor_t?
    var nativeSelectedRange: NSRange? { nativeSelectionLifecycle.selection }
    var nativeSelectionInteractionActive: Bool { nativeSelectionLifecycle.interactionIsActive }
    var prefersNativeSelectionFirstResponder: Bool { nativeSelectionLifecycle.keepsFirstResponder }
    var nativeTextInteraction: UITextInteraction?
    var nativeSelectionHandleDrag: (handle: TerminalSelectionHandle, touchOffset: CGPoint)?
    lazy var nativeSelectionHandlePanRecognizer: UIPanGestureRecognizer = {
        let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handleNativeSelectionHandlePan(_:)))
        recognizer.maximumNumberOfTouches = 1
        recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        recognizer.delegate = self
        return recognizer
    }()
    var nativeFindInteraction: UIFindInteraction?
    @available(iOS 16.0, *)
    var nativeFindSession: GhosttyNativeFindSession?
    var ghosttyFindReportedTotal: Int?
    var ghosttyFindReportedSelectedIndex: Int?
    let nativeFindDocumentIdentifier = "terminal"
    let nativeFindOverlay = TerminalNativeFindOverlayView()
    var nativeFindDecorations: [TerminalNativeFindDecoration] = [] {
        didSet {
            updateNativeFindOverlay()
        }
    }
    lazy var directTouchTapRecognizer: UITapGestureRecognizer = {
        let recognizer = UITapGestureRecognizer(
            target: self,
            action: #selector(handleDirectTouchTap(_:))
        )
        recognizer.numberOfTapsRequired = 1
        recognizer.numberOfTouchesRequired = 1
        recognizer.cancelsTouchesInView = false
        recognizer.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue)
        ]
        return recognizer
    }()
    lazy var nativeSelectionLongPressRecognizer: UILongPressGestureRecognizer = {
        let recognizer = UILongPressGestureRecognizer(
            target: self,
            action: #selector(handleNativeSelectionLongPress(_:))
        )
        recognizer.minimumPressDuration = 0.2
        recognizer.cancelsTouchesInView = false
        recognizer.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue)
        ]
        recognizer.delegate = self
        return recognizer
    }()
    let terminalScrollView = TerminalScrollView(frame: .zero)
    var scrollRecognizer: UIPanGestureRecognizer { terminalScrollView.panGestureRecognizer }
    lazy var pointerHoverRecognizer: UIHoverGestureRecognizer = {
        UIHoverGestureRecognizer(target: self, action: #selector(handlePointerHover(_:)))
    }()
    lazy var pinchRecognizer: UIPinchGestureRecognizer = {
        let recognizer = UIPinchGestureRecognizer(
            target: self,
            action: #selector(handlePinchGesture(_:))
        )
        recognizer.requiresExclusiveTouchType = false
        recognizer.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue)
        ]
        return recognizer
    }()
    var editMenuInteraction: UIEditMenuInteraction?
    weak var terminalTitleEditor: UIAlertController?
    var editMenuPresentation: TerminalEditMenuPresentation = .selection
    var activePointerButton: TerminalPointerButton?

    /// Observer for config reload notifications
    var configReloadObserver: NSObjectProtocol?
    var inputModeObserver: NSObjectProtocol?
    var hardwareKeyboardObservers: [NSObjectProtocol] = []
    var hardwareKeyboardAttachment = HardwareKeyboardAttachment.notDetected
    var hasHardwareKeyboardAttached: Bool { hardwareKeyboardAttachment.isAttached }

    // MARK: - Text Input (for spacebar cursor control)
    var textInputModel = TerminalTextInputModel()
    var pendingSystemTextInputHardwareKeys: [UIKey] = []
    var suppressIMEProxyCallbacks = false
    var renderedIMEPreeditText: String?
    lazy var imeProxyTextView: TerminalIMEProxyTextView = {
        let textView = TerminalIMEProxyTextView(frame: bounds)
        textView.terminalOwner = self
        textView.backgroundColor = .clear
        textView.isOpaque = false
        textView.isUserInteractionEnabled = true
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.spellCheckingType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        if #available(iOS 17.0, *) {
            textView.inlinePredictionType = .no
        }
        return textView
    }()
    lazy var terminalZoomCommands = makeTerminalZoomKeyCommands(
        action: #selector(handleTerminalZoomCommand(_:))
    )
    lazy var terminalSplitCommands = makeTerminalSplitKeyCommands(
        action: #selector(handleTerminalSplitCommand(_:))
    )
    var hardwarePressesSentToGhostty: [UInt16: Ghostty.Input.KeyEvent] = [:]
    var systemTextInputPresses: Set<UInt16> = []
    var terminalAltOptionKeyCodes: Set<UInt16> = []

    struct HardwarePressResult {
        var forwardedToSystem: Set<UIPress> = []
        var didHandleGhosttyInput = false
    }

    // MARK: - Rendering Components

    let renderingSetup = GhosttyRenderingSetup()


    // MARK: - Initialization
    /// Create a terminal surface and install its input handlers.
    init(
        frame: CGRect,
        worktreePath: String,
        ghosttyApp: ghostty_app_t,
        appWrapper: GhosttyRuntime? = nil,
        paneId: String? = nil,
        command: String? = nil,
        terminalAccessoryInputSnapshot: TerminalAccessoryInputSnapshot,
        useCustomIO: Bool = false
    ) {
        self.worktreePath = worktreePath
        self.ghosttyApp = ghosttyApp
        self.ghosttyAppWrapper = appWrapper
        self.paneId = paneId
        self.initialCommand = command
        self.terminalAccessoryInputSnapshot = terminalAccessoryInputSnapshot
        self.useCustomIO = useCustomIO

        // Use a reasonable default size if frame is zero
        let initialFrame = frame.width > 0 && frame.height > 0 ? frame : CGRect(x: 0, y: 0, width: 800, height: 600)
        super.init(frame: initialFrame)
        configureTerminalView()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    isolated deinit {
        cleanup()
    }

    /// Explicitly cleanup the terminal before removal from view hierarchy.
    /// Call this in dismantleUIView to ensure proper cleanup.

    // MARK: - Layer Type
    // On iOS, Ghostty adds its own IOSurfaceLayer as a sublayer of the view's
    // existing CALayer. Keep the default layer type to avoid CAMetalLayer
    // interfering with sublayer rendering/compositing.




    // MARK: - UIView Overrides

    // Set by the keyboard coordinator; view selection alone does not grant input.
    var terminalInputAcquisitionAllowed = false

    var acceptsTerminalInput = true {
        didSet {
            if !acceptsTerminalInput {
                stopTerminalScrolling()
                cancelTrackedHardwareInput()
            }
        }
    }
    var keyboardFocusPolicy = TerminalKeyboardFocusPolicy()
    var suppressDirectTouchKeyboardFocusUntil = Date.distantPast
    var suppressAccessoryForMissingSoftwareKeyboard = false
    let hiddenKeyboardInputView = TerminalSuppressedKeyboardInputView()
    #if DEBUG
    enum KeyboardUITestSoftwareKeyboardFailure: Equatable {
        case none
        case untilSessionRebuild
    }

    var keyboardHideRequestCount = 0
    var keyboardInputSessionRebuildCount = 0
    var keyboardInputViewReloadCount = 0
    var keyboardUITestHardwareKeyboardOverride: Bool?
    var keyboardUITestSoftwareKeyboardFailure = KeyboardUITestSoftwareKeyboardFailure.none
    #endif
    var onWindowAttachmentChange: ((Bool) -> Void)?
    /// Reports terminal touches; isFocusTap marks a completed tap for text input.
    var onTerminalDirectTouch: ((_ isFocusTap: Bool) -> Void)?
    var onHardwareKeyboardAttachmentChange: (() -> Void)?
    var onKeyboardAccessoryHideRequested: (() -> Void)?
    var onFindNavigatorVisibilityChange: ((Bool) -> Void)?
    var findNavigatorLifecycle = TerminalFindNavigatorLifecycle()

    // MARK: - Scroll Gesture

    static let selectionAutoscrollEdgeInset: Double = 56
    static let selectionAutoscrollMaximumDelta: Double = 12

    var selectionAutoscrollDisplayLink: CADisplayLink?
    var selectionAutoscrollRemainder: Double = 0
    var selectionAutoscrollLocation: CGPoint?
    var selectionAutoscrollMods: Ghostty.Input.Mods = []

}

#endif
