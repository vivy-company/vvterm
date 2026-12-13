#if os(iOS) && DEBUG
import Combine
import SwiftUI
import UIKit

extension TerminalKeyboardUITestHarness {
    var nonTerminalSurface: some View {
        Button("Other Surface") { }
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.08))
            .accessibilityIdentifier("vvterm.keyboardTest.nonTerminalSurface")
    }

    @ViewBuilder
    var floatingInputControl: some View {
        switch floatingControlPresentation {
        case .visible(let style):
            let runtime = voiceInputRuntimeStore.runtime(for: Self.paneId)
            TerminalFloatingInputControl(
                style: style,
                preferences: floatingControlPreferences,
                hasProAccess: hasFloatingControlProAccess,
                voiceEnabled: true,
                terminalIsReady: terminalReady,
                phase: floatingInputPhase,
                audioService: runtime.audioService,
                onVoiceToggle: { _ = terminalView?.triggerVoiceInput() },
                onCancelVoice: cancelVoiceTest,
                onShowKeyboard: requestSoftwareKeyboard,
                onSendReturn: sendReturnFromFloatingControl,
                onSystemAction: { action in
                    guard terminalView?.performAccessorySystemAction(action) == true else {
                        return
                    }
                    presentationState.applyVoiceEvent(
                        .systemActionSent(action),
                        for: Self.paneId
                    )
                },
                onMove: { horizontalFraction, verticalFraction in
                    floatingControlPreferences.hiddenSide = nil
                    floatingControlPreferences.horizontalFraction = horizontalFraction
                    floatingControlPreferences.verticalFraction = verticalFraction
                    floatingControlPreferences = floatingControlPreferences.normalized()
                },
                onHide: { side, verticalFraction in
                    floatingControlPreferences.hiddenSide = side
                    floatingControlPreferences.verticalFraction = verticalFraction
                    floatingControlPreferences = floatingControlPreferences.normalized()
                },
                onShow: {
                    if let hiddenSide = floatingControlPreferences.hiddenSide {
                        floatingControlPreferences.horizontalFraction =
                            hiddenSide.restoredHorizontalFraction
                    }
                    floatingControlPreferences.hiddenSide = nil
                },
                onResetPosition: {
                    floatingControlPreferences.hiddenSide = nil
                    floatingControlPreferences.horizontalFraction =
                        TerminalFloatingControlPreferences.defaultHorizontalFraction
                    floatingControlPreferences.verticalFraction =
                        TerminalFloatingControlPreferences.defaultVerticalFraction
                }
            )
        case .hidden:
            EmptyView()
        }
    }

    static func floatingControlPreferencesForUITest()
        -> TerminalFloatingControlPreferences {
        let arguments = Foundation.ProcessInfo.processInfo.arguments
        if arguments.contains("--vvterm-ui-test-floating-style-off") {
            return TerminalFloatingControlPreferences(style: .off)
        }
        if arguments.contains("--vvterm-ui-test-floating-style-radial") {
            let usesManyActions = arguments.contains(
                "--vvterm-ui-test-floating-many-actions"
            )
            let usesBackspacePrimary = arguments.contains(
                "--vvterm-ui-test-floating-primary-backspace"
            )
            let systemActions: [TerminalAccessorySystemActionID] =
                usesManyActions || usesBackspacePrimary
                    ? [.backspace, .escape, .tab, .arrowUp, .arrowDown, .arrowLeft]
                    : [.escape, .tab]
            let primaryAction: TerminalFloatingControlPreferences.Action =
                usesBackspacePrimary ? .system(.backspace) : .voiceInput
            return TerminalFloatingControlPreferences(
                style: .radial,
                radialActionLayout: .init(
                    primaryAction: primaryAction,
                    secondaryActions: ([.voiceInput, .keyboard]
                        + systemActions.map(TerminalFloatingControlPreferences.Action.system))
                        .filter { $0 != primaryAction }
                ),
                horizontalFraction: arguments.contains(
                    "--vvterm-ui-test-floating-bottom-right"
                ) ? 1 : TerminalFloatingControlPreferences.defaultHorizontalFraction,
                verticalFraction: arguments.contains(
                    "--vvterm-ui-test-floating-bottom-right"
                ) ? 1 : TerminalFloatingControlPreferences.defaultVerticalFraction
            )
        }
        if arguments.contains("--vvterm-ui-test-floating-bottom-right") {
            return TerminalFloatingControlPreferences(
                horizontalFraction: 1,
                verticalFraction: 1
            )
        }
        return .defaultValue
    }

    func toggleVoiceTest(style: TerminalVoicePresentationState.RecordingStyle) {
        let operation = voiceInputRuntimeStore.runtime(for: Self.paneId)
            .recordingOperation
        if operation.isActive {
            finishVoiceTest()
            return
        }

        presentationState.applyVoiceEvent(.recordingStarted(style), for: Self.paneId)
        operation.startRecording(
            operation: { _ in },
            onFailure: { _ in
                presentationState.applyVoiceEvent(.recordingStopped, for: Self.paneId)
            }
        )
    }

    func finishVoiceTest() {
        let operation = voiceInputRuntimeStore.runtime(for: Self.paneId)
            .recordingOperation
        let delaysTranscription = simulatesSlowFloatingTranscription
        _ = operation.startProcessing(
            operation: { _ in
                if delaysTranscription {
                    try await Task.sleep(for: .seconds(8))
                }
                return "test transcript"
            },
            onSuccess: { _ in
                presentationState.applyVoiceEvent(
                    keyboardCoordinator.isUserHidden ? .transcriptionSent : .recordingStopped,
                    for: Self.paneId
                )
            },
            onFailure: { _ in
                presentationState.applyVoiceEvent(.recordingStopped, for: Self.paneId)
            }
        )
    }

    func cancelVoiceTest() {
        voiceInputRuntimeStore.runtime(for: Self.paneId).cancel()
        presentationState.applyVoiceEvent(.recordingStopped, for: Self.paneId)
    }

    private func sendReturnFromFloatingControl() {
        guard terminalView?.sendReturnKey() == true else { return }
        presentationState.applyVoiceEvent(.pendingReturnDismissed, for: Self.paneId)
    }

    func noteKeyboardFrame(_ note: Notification) {
        guard !simulatesKeyboardFrames else { return }
        guard let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else {
            return
        }
        let screenBounds = terminalView?.window?.screen.bounds ?? UIScreen.main.bounds
        let overlap = screenBounds.intersection(frame)
        let height = overlap.isNull ? 0 : overlap.height
        let visible = height >= 100
        if visible != keyboardVisible {
            if visible {
                keyboardShowTransitionCount += 1
            } else {
                keyboardHideTransitionCount += 1
            }
        }
        keyboardHeight = visible ? height : 0
        keyboardVisible = visible
        keyboardFrame = visible ? frame : nil
        refreshDiagnostics()
    }

    func noteKeyboardHidden() {
        guard !simulatesKeyboardFrames else { return }
        if keyboardVisible {
            keyboardHideTransitionCount += 1
        }
        keyboardVisible = false
        keyboardHeight = 0
        keyboardFrame = nil
        refreshDiagnostics()
    }

    func refreshDiagnostics() {
        guard let terminalView else {
            diagnostics = "notReady ghostty=\(ghosttyApp.readiness.rawValue)"
            return
        }
        let terminalDiagnostics = terminalView.keyboardUITestDiagnostics(
            keyboardVisible: keyboardVisible,
            keyboardHeight: keyboardHeight
        )
        observeKeyboardAccessoryPairing(terminalDiagnostics: terminalDiagnostics)
        let primaryMousePresses = mouseReportCount(buttonPattern: "0", terminator: "M")
        let primaryMouseReleases = mouseReportCount(buttonPattern: "0", terminator: "m")
        let mouseScrollReports = mouseReportCount(buttonPattern: "6[45]", terminator: "M")
        let lowercaseHInputs = inputByteCount(0x68)
        let uppercaseHInputs = inputByteCount(0x48)
        let backspaceInputs = inputByteCount(0x7F)
        diagnostics = "coordinatorKeyboardVisible=\(keyboardCoordinator.isSoftwareKeyboardVisible) "
            + terminalDiagnostics + " " + keyboardAvoidanceDiagnostics(for: terminalView)
            + " keyboardPresentation=\(keyboardPresentationDescription)"
            + " cachedTerminalBackground=\(UserDefaults.standard.string(forKey: "terminalBackgroundColor") ?? "none")"
            + " userHidden=\(keyboardCoordinator.isUserHidden)"
            + " keyboardShows=\(keyboardShowTransitionCount) keyboardHides=\(keyboardHideTransitionCount)"
            + " foreignKeyboardFrames=\(foreignKeyboardFrameInjectionCount)"
            + " accessoryPairingObservation=\(keyboardAccessoryPairingObservation.status)"
            + " orphanAccessoryObserved=\(keyboardAccessoryPairingObservation.observedAccessoryOnly)"
            + " reconnect=\(lifecycleStatus.rawValue) inputHex=\(receivedInputHex)"
            + " returnInputs=\(returnInputCount) codexResponses=\(codexResponseCount)"
            + " outputBursts=\(completedOutputBurstCount)"
            + " selectionOutputRows=\(selectionOutputRows) selectionRedraws=\(selectionRedraws)"
            + " linkCellHeight=\(terminalView.cellSize.height)"
            + " scrollOffsetY=\(metricText(terminalView.terminalScrollView.contentOffset.y))"
            + " scrollMaximumY=\(metricText(terminalView.terminalScrollView.contentSize.height - terminalView.terminalScrollView.bounds.height))"
            + " scrollRow=\(terminalView.scrollbar?.offset ?? 0)"
            + " scrollDecelerating=\(terminalView.terminalScrollView.isDecelerating)"
            + " selectionCellWidth=\(terminalView.cellSize.width)"
            + " openedLink=\(openedLink?.absoluteString ?? "none")"
            + " findPresented=\(terminalView.isFindNavigatorVisible)"
            + " mouseCaptured=\(terminalView.surface?.mouseCaptured == true)"
            + " primaryMousePresses=\(primaryMousePresses) primaryMouseReleases=\(primaryMouseReleases)"
            + " mouseMotionReports=\(mouseReportCount(buttonPattern: "35", terminator: "M"))"
            + " mouseScrollReports=\(mouseScrollReports) zoomActions=\(zoomActionCount)"
            + " lastZoomAction=\(lastZoomAction)"
            + " paneShortcutActions=\(paneShortcutActionCount)"
            + " lastPaneShortcutAction=\(lastPaneShortcutAction)"
            + " paneFocusActions=\(paneFocusActionCount)"
            + " lastPaneCloseDialogAction=\(lastPaneCloseDialogAction)"
            + " lowercaseHInputs=\(lowercaseHInputs) uppercaseHInputs=\(uppercaseHInputs)"
            + " backspaceInputs=\(backspaceInputs)"
    }

    private func inputByteCount(_ byte: UInt8) -> Int {
        receivedInput.reduce(into: 0) { count, receivedByte in
            if receivedByte == byte {
                count += 1
            }
        }
    }

    private func mouseReportCount(buttonPattern: String, terminator: Character) -> Int {
        let reports = String(decoding: receivedInput, as: UTF8.self)
        let pattern = "\u{1B}\\[<\(buttonPattern);[0-9]+;[0-9]+\(terminator)"
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return 0 }
        return expression.numberOfMatches(
            in: reports,
            range: NSRange(reports.startIndex..<reports.endIndex, in: reports)
        )
    }

    private func observeKeyboardAccessoryPairing(terminalDiagnostics: String) {
        guard case .observing(let accessoryOnlyObserved) = keyboardAccessoryPairingObservation else {
            return
        }

        let accessoryAttached = terminalDiagnostics.contains("accessoryAttached=true")
        let observedAccessoryOnly = accessoryOnlyObserved || (accessoryAttached && !keyboardVisible)
        if keyboardVisible, accessoryAttached {
            keyboardAccessoryPairingObservation = .completed(
                accessoryOnlyObserved: observedAccessoryOnly
            )
            return
        }

        keyboardAccessoryPairingObservation = .observing(
            accessoryOnlyObserved: observedAccessoryOnly
        )
    }
}
#endif
