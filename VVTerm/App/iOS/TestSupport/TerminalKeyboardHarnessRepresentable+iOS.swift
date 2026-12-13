#if os(iOS) && DEBUG
import Combine
import SwiftUI
import UIKit

struct TerminalKeyboardHarnessRepresentable: UIViewRepresentable {
    @EnvironmentObject var ghosttyApp: GhosttyRuntime
    let tabManager: TerminalTabManager
    @Binding var terminalView: GhosttyTerminalView?
    @Binding var terminalReady: Bool
    let focusRequestID: Int
    let paneId: UUID
    var surfaceIdentifier = "vvterm.keyboardTest.terminalSurface"
    var surfaceLabel = "Terminal Keyboard Test Surface"
    let onInput: (Data) -> Void
    let onZoomAction: (TerminalZoomAction) -> Void
    let onPaneKeyboardShortcut: (TerminalSplitCommand) -> Void
    let onPaneFocus: () -> Void

    func makeUIView(context: Context) -> TerminalKeyboardHarnessContainerView {
        TerminalKeyboardHarnessContainerView()
    }

    func updateUIView(_ uiView: TerminalKeyboardHarnessContainerView, context: Context) {
        uiView.tabManager = tabManager
        uiView.paneId = paneId
        uiView.onInput = onInput
        uiView.onZoomAction = onZoomAction
        uiView.onPaneKeyboardShortcut = onPaneKeyboardShortcut
        uiView.onPaneFocus = onPaneFocus
        uiView.surfaceIdentifier = surfaceIdentifier
        uiView.surfaceLabel = surfaceLabel
        uiView.installTerminalIfNeeded(app: ghosttyApp.app, appWrapper: ghosttyApp)
        uiView.requestKeyboardFocusIfNeeded(focusRequestID: focusRequestID)

        if let installedTerminal = uiView.terminalView, terminalView !== installedTerminal {
            DispatchQueue.main.async {
                terminalView = installedTerminal
                terminalReady = true
            }
        }
    }

    static func dismantleUIView(_ uiView: TerminalKeyboardHarnessContainerView, coordinator: ()) {
        uiView.releaseTerminalInput()
        guard let terminal = uiView.terminalView,
              let tabManager = uiView.tabManager,
              let paneId = uiView.paneId else { return }
        Task { @MainActor in
            tabManager.unregisterTerminalSurface(terminal, for: paneId)
        }
    }
}

final class TerminalKeyboardHarnessContainerView: UIView {
    weak var terminalView: GhosttyTerminalView?
    // This non-interactive anchor keeps pinch touches clear of harness controls.
    private let gestureSurface: UIView = {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "vvterm.keyboardTest.gestureSurface"
        view.accessibilityLabel = "Terminal Gesture Test Surface"
        return view
    }()
    weak var tabManager: TerminalTabManager?
    var paneId: UUID?
    var onInput: ((Data) -> Void)?
    var onZoomAction: ((TerminalZoomAction) -> Void)?
    var onPaneKeyboardShortcut: ((TerminalSplitCommand) -> Void)?
    var onPaneFocus: (() -> Void)?
    var surfaceIdentifier = "vvterm.keyboardTest.terminalSurface"
    var surfaceLabel = "Terminal Keyboard Test Surface"
    private var lastHandledFocusRequestID: Int?
    private var pendingFocusRequestID = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        accessibilityIdentifier = "vvterm.keyboardTest.containerView"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func installTerminalIfNeeded(app: ghostty_app_t?, appWrapper: GhosttyRuntime) {
        guard terminalView == nil, let app else { return }

        let initialSize = bounds.size == .zero ? CGSize(width: 390, height: 844) : bounds.size
        let terminal = GhosttyTerminalView(
            frame: CGRect(origin: .zero, size: initialSize),
            worktreePath: NSHomeDirectory(),
            ghosttyApp: app,
            appWrapper: appWrapper,
            paneId: "keyboard-ui-test",
            terminalAccessoryInputSnapshot: TerminalAccessoryInputSnapshot(
                profile: .defaultValue(lastWriterDeviceId: "keyboard-ui-test"),
                showsDismissKeyboardButton: true
            ),
            useCustomIO: true
        )
        terminal.isAccessibilityElement = false
        terminal.imeProxyTextView.accessibilityIdentifier = surfaceIdentifier
        terminal.imeProxyTextView.accessibilityLabel = surfaceLabel
        terminal.imeProxyTextView.isAccessibilityElement = true
        terminal.acceptsTerminalInput = true
        terminal.keyboardUITestSetHardwareKeyboardAttached(false)
        terminal.writeCallback = { [weak self] data in
            DispatchQueue.main.async {
                self?.onInput?(data)
            }
        }
        terminal.setupWriteCallback()
        terminal.onZoomAction = { [weak self, weak terminal] action in
            guard let terminal else { return nil }
            self?.onZoomAction?(action)
            let overrides = terminal.surfacePresentationOverrides
            return TerminalZoomResult(
                presentationOverrides: overrides,
                effectiveFontSize: overrides.resolvedFontSize()
            )
        }
        terminal.onPaneKeyboardShortcut = { [weak self] action in
            self?.onPaneKeyboardShortcut?(action)
        }
        terminal.terminalContextMenuActions = TerminalContextMenuActions(
            focus: { [weak self] in self?.onPaneFocus?() },
            splitRight: {},
            splitLeft: {},
            splitDown: {},
            splitUp: {},
            currentTitle: { "" },
            setTitle: { _ in }
        )
        terminal.onReady = { [weak self, weak terminal] in
            guard let self, let terminal else { return }
            terminal.acceptsTerminalInput = true
            DispatchQueue.main.async {
                self.requestKeyboardFocusIfNeeded()
            }
        }

        addSubview(terminal)
        addSubview(gestureSurface)
        terminalView = terminal
        setNeedsLayout()

        DispatchQueue.main.async { [weak self] in
            self?.requestKeyboardFocusIfNeeded()
        }
    }

    func requestKeyboardFocusIfNeeded(focusRequestID: Int) {
        pendingFocusRequestID = focusRequestID
        requestKeyboardFocusIfNeeded()
    }

    func requestKeyboardFocusIfNeeded() {
        guard window != nil, let terminalView else { return }
        guard lastHandledFocusRequestID != pendingFocusRequestID else { return }
        lastHandledFocusRequestID = pendingFocusRequestID
        terminalView.acceptsTerminalInput = true
        _ = terminalView.requestKeyboardFocus(for: .initialActivation)
    }

    func releaseTerminalInput() {
        terminalView?.releaseTerminalInput()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            self?.requestKeyboardFocusIfNeeded()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let terminalView else { return }
        terminalView.frame = bounds
        gestureSurface.frame = CGRect(
            x: terminalView.frame.minX,
            y: terminalView.frame.minY + 300,
            width: min(100, terminalView.frame.width),
            height: max(0, min(200, terminalView.frame.height - 320))
        )
        if bounds.width > 0, bounds.height > 0 {
            terminalView.sizeDidChange(bounds.size)
        }
    }
}
#endif
