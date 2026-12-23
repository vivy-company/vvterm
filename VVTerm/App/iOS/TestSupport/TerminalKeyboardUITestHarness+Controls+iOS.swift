#if os(iOS) && DEBUG
import Combine
import SwiftUI
import UIKit

extension TerminalKeyboardUITestHarness {
    @ViewBuilder
    var inputControls: some View {
        HStack(spacing: 8) {
            Button("Terminal") {
                terminalReady = false
                showsTerminal = true
                focusRequestID += 1
            }
            .accessibilityIdentifier("vvterm.keyboardTest.mode.terminal")

            Button("Other") {
                terminalView?.releaseTerminalInput()
                terminalView = nil
                terminalReady = false
                showsTerminal = false
            }
            .accessibilityIdentifier("vvterm.keyboardTest.mode.other")

            Button("Hide") {
                terminalView?.dismissKeyboardFromToolbar()
                if simulatesKeyboardFrames {
                    applySimulatedKeyboardGeometry(.hidden)
                }
            }
            .accessibilityIdentifier("vvterm.keyboardTest.hideViaToolbar")

            Button("Keyboard") {
                requestSoftwareKeyboard()
            }
            .accessibilityIdentifier("vvterm.keyboardTest.showKeyboard")

            Menu {
                Button("Settings") {
                    presentSettings()
                }
                .accessibilityIdentifier("vvterm.keyboardTest.menu.settings")

                if simulatesKeyboardFrames {
                    Button("Cover Terminal") {
                        showingViewportCover = true
                    }
                    .accessibilityIdentifier("vvterm.keyboardTest.menu.cover")
                }

                Button("Find") {
                    showFindInput()
                }
                .accessibilityIdentifier("vvterm.keyboardTest.menu.find")

                Button("Keyboard") {
                    requestSoftwareKeyboard()
                }
                .accessibilityIdentifier("vvterm.keyboardTest.menu.showKeyboard")
            } label: {
                Text("More")
            }
            .accessibilityIdentifier("vvterm.keyboardTest.menu")

            Button("Close Alert") {
                requestPaneCloseConfirmation()
            }
            .accessibilityIdentifier("vvterm.keyboardTest.closeAlert")

            if voicePresentation.isRecording {
                Button("Finish voice test") {
                    finishVoiceTest()
                }
                .accessibilityIdentifier("vvterm.keyboardTest.voice.transcriptionSent")
            }

        }

        HStack(spacing: 8) {
            Button("Mark") {
                terminalView?.keyboardUITestSetMarkedText("nihon")
            }
            .accessibilityIdentifier("vvterm.keyboardTest.ime.mark")

            Button("Del") {
                terminalView?.keyboardUITestDeleteBackwardThroughIMEProxy()
            }
            .accessibilityIdentifier("vvterm.keyboardTest.ime.delete")

            Button("Commit") {
                terminalView?.keyboardUITestCommitMarkedText()
            }
            .accessibilityIdentifier("vvterm.keyboardTest.ime.commit")

            Button("Hardware") {
                terminalView?.keyboardUITestRequestHardwareKeyboardFocus()
            }
            .accessibilityIdentifier("vvterm.keyboardTest.hardwareFocus")

            Button("HW On") {
                if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-hardware-connection-notification") {
                    terminalView?.keyboardUITestPostHardwareKeyboardConnected()
                } else {
                    terminalView?.keyboardUITestSetHardwareKeyboardAttached(true)
                }
                if simulatesKeyboardFrames,
                   terminalView?.keyboardCoordinatorDiagnosticSnapshot()
                    .isSoftwareKeyboardSuppressed == true {
                    applySimulatedKeyboardGeometry(.hidden)
                }
            }
            .accessibilityIdentifier("vvterm.keyboardTest.hardware.attach")

            Button("HW Off") {
                terminalView?.keyboardUITestSetHardwareKeyboardAttached(false)
            }
            .accessibilityIdentifier("vvterm.keyboardTest.hardware.detach")

            Button("Lose Keyboard") {
                terminalView?.keyboardUITestBeginUnexpectedSoftwareKeyboardLoss()
            }
            .accessibilityIdentifier("vvterm.keyboardTest.keyboard.unexpectedLoss")

            Button("Input Mode") {
                NotificationCenter.default.post(
                    name: UITextInputMode.currentInputModeDidChangeNotification,
                    object: nil
                )
            }
            .accessibilityIdentifier("vvterm.keyboardTest.inputMode.changed")
        }

        HStack(spacing: 8) {
            Button("Repeat h") {
                terminalView?.keyboardUITestBeginLayoutResolvedHardwareKeyRepeat(
                    text: "h",
                    shifted: false
                )
            }
            .accessibilityIdentifier("vvterm.keyboardTest.hardwareRepeat.begin.h")

            Button("Repeat H") {
                terminalView?.keyboardUITestBeginLayoutResolvedHardwareKeyRepeat(
                    text: "H",
                    shifted: true
                )
            }
            .accessibilityIdentifier("vvterm.keyboardTest.hardwareRepeat.begin.shiftH")

            Button("Repeat Tick") {
                terminalView?.keyboardUITestFireHardwareKeyRepeat()
            }
            .accessibilityIdentifier("vvterm.keyboardTest.hardwareRepeat.tick")

            Button("Repeat Release") {
                terminalView?.keyboardUITestEndHardwareKeyRepeat()
            }
            .accessibilityIdentifier("vvterm.keyboardTest.hardwareRepeat.release")

            Button("Repeat Cancel") {
                terminalView?.keyboardUITestCancelHardwareKeyRepeat()
            }
            .accessibilityIdentifier("vvterm.keyboardTest.hardwareRepeat.cancel")
        }

        if testsAppShortcutInputs {
            HStack(spacing: 8) {
                Button("Software Cmd-D") {
                    terminalView?.keyboardUITestSendSoftwareShortcut(
                        "d",
                        modifiers: .init(command: true)
                    )
                }
                .accessibilityIdentifier("vvterm.keyboardTest.shortcut.software.cmdD")

                Button("Software Cmd-Shift-D") {
                    terminalView?.keyboardUITestSendSoftwareShortcut(
                        "D",
                        modifiers: .init(command: true)
                    )
                }
                .accessibilityIdentifier("vvterm.keyboardTest.shortcut.software.cmdShiftD")

                Button("Software Cmd-W") {
                    terminalView?.keyboardUITestSendSoftwareShortcut(
                        "w",
                        modifiers: .init(command: true)
                    )
                }
                .accessibilityIdentifier("vvterm.keyboardTest.shortcut.software.cmdW")

                Button("Toolbar Cmd-Alt-Left") {
                    terminalView?.keyboardUITestSendToolbarShortcut(
                        .arrowLeft,
                        modifiers: .init(alternate: true, command: true)
                    )
                }
                .accessibilityIdentifier("vvterm.keyboardTest.shortcut.toolbar.cmdAltLeft")

                Button("Custom Cmd-Ctrl-Right") {
                    terminalView?.keyboardUITestSendCustomShortcut(
                        .arrowRight,
                        modifiers: .init(control: true, command: true)
                    )
                }
                .accessibilityIdentifier("vvterm.keyboardTest.shortcut.custom.cmdCtrlRight")

                Button("Custom Ctrl-X") {
                    terminalView?.keyboardUITestSendCustomShortcut(
                        .x,
                        modifiers: .init(control: true)
                    )
                }
                .accessibilityIdentifier("vvterm.keyboardTest.shortcut.custom.ctrlX")
            }
        }

        Button("Cursor Bottom") {
            Task { @MainActor in
                await terminalView?.keyboardUITestMoveCursorToBottom()
            }
        }
        .accessibilityIdentifier("vvterm.keyboardTest.cursor.bottom")
    }

    @ViewBuilder
    var lifecycleControls: some View {
        HStack(spacing: 8) {
            Button("Other App") {
                lifecycleStatus = .inactive
                // The scene remains visible while another window takes focus.
                applyRouteActivation(
                    .foregroundActive,
                    windowOwnership: .notKey
                )
            }
            .accessibilityIdentifier("vvterm.keyboardTest.window.notKey")

            Button("VVTerm") {
                lifecycleStatus = .connected
                applyRouteActivation(
                    .foregroundActive,
                    windowOwnership: .key
                )
            }
            .accessibilityIdentifier("vvterm.keyboardTest.window.key")

            Button("Docked") {
                applySimulatedKeyboardGeometry(.docked)
            }
            .accessibilityIdentifier("vvterm.keyboardTest.geometry.docked")

            Button("Suggestions") {
                applySimulatedKeyboardGeometry(.docked, additionalHeight: 44)
            }
            .accessibilityIdentifier("vvterm.keyboardTest.geometry.suggestions")

            Button("Bottom Text") {
                Task { @MainActor in
                    guard let terminalView, let size = terminalView.terminalSize() else { return }
                    let row = max(1, Int(size.rows) - 1)
                    _ = await terminalView.receiveTerminalOutput(Data("\u{1B}[?1049h\u{1B}[\(row);1Hbottom selection fixture".utf8))
                }
            }
            .accessibilityIdentifier("vvterm.keyboardTest.selection.bottom")

            Button("Floating") {
                applySimulatedKeyboardGeometry(.floating)
            }
            .accessibilityIdentifier("vvterm.keyboardTest.geometry.floating")

            Button("No Frame") {
                applySimulatedKeyboardGeometry(.hidden)
            }
            .accessibilityIdentifier("vvterm.keyboardTest.geometry.hidden")

            if simulatesKeyboardFrames {
                Button("System Hide") {
                    keyboardCoordinator.keyboardUITestReceiveSoftwareKeyboardHidden()
                    applySimulatedKeyboardGeometry(.hidden)
                    keyboardCoordinator.keyboardUITestReceiveSoftwareKeyboardHidden()
                }
                .accessibilityIdentifier("vvterm.keyboardTest.geometry.systemHide")
            }

            Button("Foreign KB") {
                simulateSameScreenForeignKeyboardFrame()
            }
            .accessibilityIdentifier("vvterm.keyboardTest.geometry.foreignDocked")
        }

        HStack(spacing: 8) {
            Button("Inactive") {
                lifecycleStatus = .inactive
                applyRouteActivation(.foregroundInactive)
            }
            .accessibilityIdentifier("vvterm.keyboardTest.scene.inactive")

            Button("Active") {
                lifecycleStatus = .connected
                applyRouteActivation(.foregroundActive)
            }
            .accessibilityIdentifier("vvterm.keyboardTest.scene.active")

            Button("Shield") {
                handleSceneWillDeactivate(
                    Notification(
                        name: UIScene.willDeactivateNotification,
                        object: terminalView?.window?.windowScene
                    )
                )
                simulatesPrivacyShield = true
                lifecycleStatus = .inactive
            }
            .accessibilityIdentifier("vvterm.keyboardTest.privacy.shield")

            Button("Resume") {
                if simulatesStaleLightAccessoryCacheOnResume {
                    UserDefaults.standard.set(
                        "#ffffff",
                        forKey: "terminalBackgroundColor"
                    )
                }
                simulatesPrivacyShield = false
                lifecycleStatus = .inactive
                applyRouteActivation(.foregroundInactive)
                // Face ID removes the lock gate before UIKit finishes
                // returning the terminal scene to foreground-active.
                // Reproduce that ordering before the final recovery.
                DispatchQueue.main.async {
                    lifecycleStatus = .connected
                    applyRouteActivation(.foregroundActive)
                    terminalView?.resumeRendering()
                    tabManager.keyboardCoordinator
                        .activeTerminalContentDidBecomeVisible(for: Self.paneId)
                }
            }
            .accessibilityIdentifier("vvterm.keyboardTest.privacy.resume")

            Button("Reset Terminal") {
                Task {
                    guard let terminalView else { return }
                    _ = await terminalView.receiveTerminalOutput(Data("\u{1B}c".utf8))
                }
            }
            .accessibilityIdentifier("vvterm.keyboardTest.selection.reset")

            Button("Latest Output") {
                _ = terminalView?.surface?.perform(action: "scroll_to_bottom")
                terminalView?.requestRender()
            }
            .accessibilityIdentifier("vvterm.keyboardTest.selection.latest")

            Button("Selection Output") {
                selectionOutputRequestID += 1
            }
            .accessibilityIdentifier("vvterm.keyboardTest.selection.output")

            Button("Output Burst") {
                outputBurstRequestID += 1
            }
            .accessibilityIdentifier("vvterm.keyboardTest.output.burst")
        }
    }
}
#endif
