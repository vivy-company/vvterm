#if os(iOS) && DEBUG
import Combine
import SwiftUI
import UIKit

struct TerminalSplitKeyboardUITestHarness: View {
    private static let firstPaneId = UUID(uuidString: "98B81AB0-ACF4-4555-A94D-399AE384C61E")!
    private static let secondPaneId = UUID(uuidString: "4405E542-FE33-4D06-9F8A-ABF93A0CFA8F")!

    @EnvironmentObject private var ghosttyApp: GhosttyRuntime
    private let tabManager: TerminalTabManager
    @ObservedObject private var keyboardCoordinator: TerminalKeyboardCoordinator
    @State private var firstTerminal: GhosttyTerminalView?
    @State private var secondTerminal: GhosttyTerminalView?
    @State private var firstReady = false
    @State private var secondReady = false
    @State private var receivedInputHexByPane: [UUID: String] = [:]
    @State private var focusedPaneId = Self.firstPaneId
    @State private var keyboardVisible = false
    @State private var keyboardHeight: CGFloat = 0
    @State private var paneShortcutActionCount = 0
    @State private var lastPaneShortcutAction = "none"
    @State private var diagnostics = "notReady"

    private let diagnosticTimer = Timer.publish(every: 0.15, on: .main, in: .common).autoconnect()

    init(tabManager: TerminalTabManager) {
        self.tabManager = tabManager
        _keyboardCoordinator = ObservedObject(
            wrappedValue: tabManager.keyboardCoordinator
        )
    }

    private var isReady: Bool {
        firstReady && secondReady
    }

    private var focusedTerminal: GhosttyTerminalView? {
        focusedPaneId == Self.firstPaneId ? firstTerminal : secondTerminal
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 1) {
                terminalSurface(
                    terminal: $firstTerminal,
                    ready: $firstReady,
                    paneId: Self.firstPaneId,
                    identifier: "vvterm.keyboardTest.terminalSurface.first",
                    label: "First Terminal Pane"
                )
                terminalSurface(
                    terminal: $secondTerminal,
                    ready: $secondReady,
                    paneId: Self.secondPaneId,
                    identifier: "vvterm.keyboardTest.terminalSurface.second",
                    label: "Second Terminal Pane"
                )
            }
            .background(.black)
            .terminalKeyboardAvoidance(
                focusedPaneId: focusedPaneId,
                paneIds: [Self.firstPaneId, Self.secondPaneId],
                terminalSurfaceChange: terminal(for: focusedPaneId).map {
                    .registered(paneId: focusedPaneId, surfaceIdentity: ObjectIdentifier($0))
                },
                terminalProvider: terminal(for:),
                keyboardCoordinator: keyboardCoordinator,
                scope: .container,
                enabledOverride: false
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(isReady ? "ready=true" : "ready=false")
                    .accessibilityIdentifier("vvterm.keyboardTest.ready")
                Text(diagnostics)
                    .accessibilityIdentifier("vvterm.keyboardTest.diagnostics")
                    .lineLimit(4)
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.white)
            .padding(8)
            .background(.black.opacity(0.72))
            .allowsHitTesting(false)

            HStack {
                Spacer()
                Button("Pane A") {
                    focus(Self.firstPaneId)
                }
                .accessibilityIdentifier("vvterm.keyboardTest.focus.first")
                Button("Pane B") {
                    focus(Self.secondPaneId)
                }
                .accessibilityIdentifier("vvterm.keyboardTest.focus.second")
                Button("Keyboard") {
                    tabManager.keyboardCoordinator.userRequestedShow()
                }
                .accessibilityIdentifier("vvterm.keyboardTest.showKeyboard")
                Button("HW On") {
                    firstTerminal?.keyboardUITestSetHardwareKeyboardAttached(true)
                    secondTerminal?.keyboardUITestSetHardwareKeyboardAttached(true)
                }
                .accessibilityIdentifier("vvterm.keyboardTest.hardware.attach")
            }
            .buttonStyle(.borderedProminent)
            .padding(8)

            HStack(spacing: 8) {
                Button("Registered Cmd-D") {
                    focusedTerminal?.keyboardUITestSendRegisteredKeyCommand(
                        "d",
                        modifiers: .command
                    )
                }
                .accessibilityIdentifier("vvterm.keyboardTest.command.cmdD")

                Button("Registered Cmd-Alt-Left") {
                    focusedTerminal?.keyboardUITestSendRegisteredKeyCommand(
                        UIKeyCommand.inputLeftArrow,
                        modifiers: [.command, .alternate]
                    )
                }
                .accessibilityIdentifier("vvterm.keyboardTest.command.cmdAltLeft")

                Button("Registered Cmd-Ctrl-Right") {
                    focusedTerminal?.keyboardUITestSendRegisteredKeyCommand(
                        UIKeyCommand.inputRightArrow,
                        modifiers: [.command, .control]
                    )
                }
                .accessibilityIdentifier("vvterm.keyboardTest.command.cmdCtrlRight")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 52)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .topTrailing)

            HStack(spacing: 8) {
                Button("Hide") {
                    keyboardCoordinator.userRequestedHide()
                }
                .accessibilityIdentifier("vvterm.keyboardTest.hideViaToolbar")
                Button("Pad 32") {
                    applyContentPadding(32)
                }
                .accessibilityIdentifier("vvterm.keyboardTest.padding.maximum")

                Button("Pad 0") {
                    applyContentPadding(0)
                }
                .accessibilityIdentifier("vvterm.keyboardTest.padding.zero")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 96)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .topTrailing)

            HStack(spacing: 8) {
                Button("Cmd [") {
                    focusedTerminal?.keyboardUITestSendRegisteredKeyCommand("[", modifiers: .command)
                }
                .accessibilityIdentifier("vvterm.keyboardTest.command.previousPane")
                Button("Cmd ]") {
                    focusedTerminal?.keyboardUITestSendRegisteredKeyCommand("]", modifiers: .command)
                }
                .accessibilityIdentifier("vvterm.keyboardTest.command.nextPane")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 148)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .topTrailing)
        }
        .task {
            ghosttyApp.startIfNeeded()
        }
        .onChange(of: firstReady) { _ in
            configureIfReady()
        }
        .onChange(of: secondReady) { _ in
            configureIfReady()
        }
        .onReceive(diagnosticTimer) { _ in
            refreshDiagnostics()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) {
            noteKeyboardFrame($0)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) {
            noteKeyboardFrame($0)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            noteKeyboardHidden()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            noteKeyboardHidden()
        }
    }

    private func terminalSurface(
        terminal: Binding<GhosttyTerminalView?>,
        ready: Binding<Bool>,
        paneId: UUID,
        identifier: String,
        label: String
    ) -> some View {
        TerminalKeyboardHarnessRepresentable(
            tabManager: tabManager,
            terminalView: terminal,
            terminalReady: ready,
            focusRequestID: 0,
            paneId: paneId,
            surfaceIdentifier: identifier,
            surfaceLabel: label,
            onInput: { data in
                receivedInputHexByPane[paneId] = data.map { String(format: "%02x", $0) }.joined()
            },
            onZoomAction: { _ in },
            onPaneKeyboardShortcut: { action in
                paneShortcutActionCount += 1
                lastPaneShortcutAction = String(describing: action)
                switch action {
                case .selectPrevious, .selectLeft, .selectAbove:
                    focus(Self.firstPaneId)
                case .selectNext, .selectRight, .selectBelow:
                    focus(Self.secondPaneId)
                default:
                    break
                }
            },
            onPaneFocus: {
                focus(paneId)
            }
        )
        .terminalKeyboardAvoidance(
            focusedPaneId: focusedPaneId == paneId ? paneId : nil,
            paneIds: [paneId],
            terminalSurfaceChange: terminal.wrappedValue.map {
                .registered(paneId: paneId, surfaceIdentity: ObjectIdentifier($0))
            },
            terminalProvider: { _ in terminal.wrappedValue },
            keyboardCoordinator: keyboardCoordinator,
            enabledOverride: false
        )
    }

    private func configureIfReady() {
        guard isReady, let firstTerminal, let secondTerminal else { return }
        let manager = tabManager
        for (paneId, terminal) in [
            (Self.firstPaneId, firstTerminal),
            (Self.secondPaneId, secondTerminal),
        ] {
            if manager.sessionState.paneState(for: paneId) == nil {
                let tab = TerminalTab(serverId: UUID(), title: "Split keyboard test")
                manager.sessionState.setPaneState(TerminalPaneState(
                    paneId: paneId,
                    tabId: tab.id,
                    serverId: tab.serverId
                ))
            }
            manager.registerTerminalSurface(terminal, for: paneId)
            manager.updatePaneState(paneId, connectionState: .connected)
        }
        focus(Self.firstPaneId)
        manager.keyboardCoordinator.setViewActive(true)
    }

    private func focus(_ paneId: UUID) {
        guard let firstTerminal, let secondTerminal else { return }
        focusedPaneId = paneId
        firstTerminal.acceptsTerminalInput = paneId == Self.firstPaneId
        secondTerminal.acceptsTerminalInput = paneId == Self.secondPaneId
        tabManager.keyboardCoordinator.setActivePane(paneId)
    }

    private func terminal(for paneId: UUID) -> GhosttyTerminalView? {
        paneId == Self.firstPaneId ? firstTerminal : secondTerminal
    }

    private func noteKeyboardFrame(_ note: Notification) {
        guard let terminal = focusedTerminal,
              let window = terminal.window,
              (note.object as? UIScreen).map({ $0 === window.screen }) != false,
              let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?
                .cgRectValue else {
            return
        }
        let overlap = window.screen.bounds.intersection(frame)
        keyboardHeight = overlap.isNull ? 0 : overlap.height
        keyboardVisible = keyboardHeight >= 100
    }

    private func noteKeyboardHidden() {
        keyboardVisible = false
        keyboardHeight = 0
    }

    private func refreshDiagnostics() {
        guard let focusedTerminal else {
            diagnostics = "notReady"
            return
        }
        let firstSize = firstTerminal?.terminalSize()
        let secondSize = secondTerminal?.terminalSize()
        let totalReloads = (firstTerminal?.keyboardUITestInputViewReloadCount ?? 0)
            + (secondTerminal?.keyboardUITestInputViewReloadCount ?? 0)
        let totalRebuilds = (firstTerminal?.keyboardUITestInputSessionRebuildCount ?? 0)
            + (secondTerminal?.keyboardUITestInputSessionRebuildCount ?? 0)
        let layoutBottomGap: CGFloat
        if let window = focusedTerminal.window {
            let terminalFrame = focusedTerminal.convert(focusedTerminal.bounds, to: window)
            layoutBottomGap = max(0, window.bounds.maxY - terminalFrame.maxY)
        } else {
            layoutBottomGap = -1
        }
        diagnostics = focusedTerminal.keyboardUITestDiagnostics(
            keyboardVisible: keyboardVisible,
            keyboardHeight: keyboardHeight
        ) + " focusedPane=\(focusedPaneId == Self.firstPaneId ? "first" : "second")"
            + " totalInputReloads=\(totalReloads)"
            + " totalInputRebuilds=\(totalRebuilds)"
            + " coordinatorKeyboardVisible=\(keyboardCoordinator.isSoftwareKeyboardVisible)"
            + " layoutBottomGap=\(layoutBottomGap)"
            + " paddingX=\(ghosttyApp.configuration.contentPadding.horizontal)"
            + " paddingY=\(ghosttyApp.configuration.contentPadding.vertical)"
            + " firstGridCols=\(firstSize?.columns ?? 0)"
            + " firstGridRows=\(firstSize?.rows ?? 0)"
            + " secondGridCols=\(secondSize?.columns ?? 0)"
            + " secondGridRows=\(secondSize?.rows ?? 0)"
            + " paneShortcutActions=\(paneShortcutActionCount)"
            + " lastPaneShortcutAction=\(lastPaneShortcutAction)"
            + " userHidden=\(keyboardCoordinator.isUserHidden)"
            + " firstInputHex=\(receivedInputHexByPane[Self.firstPaneId] ?? "none")"
            + " secondInputHex=\(receivedInputHexByPane[Self.secondPaneId] ?? "none")"
    }

    private func applyContentPadding(_ points: Double) {
        let configuration = ghosttyApp.configuration
        ghosttyApp.applyConfiguration(Ghostty.RuntimeConfiguration(
            fontSelection: configuration.fontSelection,
            fontSize: configuration.fontSize,
            contentPadding: TerminalContentPadding(horizontal: points, vertical: points),
            cursorStyleRawValue: configuration.cursorStyle.rawValue,
            cursorBlink: configuration.cursorBlink,
            optionAsAltModeRawValue: configuration.optionAsAltMode.rawValue,
            remoteClipboardPolicyRawValue: configuration.remoteClipboardPolicy.rawValue
        ))
    }
}
#endif
