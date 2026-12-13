#if os(iOS) && DEBUG
import Combine
import SwiftUI
import UIKit

extension TerminalKeyboardUITestHarness {
    @ViewBuilder
    var body: some View {
        ZStack(alignment: .topLeading) {
            if showsTerminal {
                TerminalKeyboardHarnessRepresentable(
                    tabManager: tabManager,
                    terminalView: $terminalView,
                    terminalReady: $terminalReady,
                    focusRequestID: focusRequestID,
                    paneId: Self.paneId,
                    onInput: { data in
                        receivedInputHex = data.map { String(format: "%02x", $0) }.joined()
                        receivedInput.append(data)
                        if data.contains(0x0D) {
                            returnInputCount += 1
                        }
                        if simulatesCodexTUIResponse, data.contains(0x0D), codexResponseCount == 0 {
                            codexResponseCount += 1
                            Task { @MainActor in
                                guard let terminalView else { return }
                                _ = await terminalView.receiveTerminalOutput(Self.codexTUIResponse)
                            }
                        }
                    },
                    onZoomAction: { action in
                        zoomActionCount += 1
                        switch action {
                        case .zoomIn:
                            lastZoomAction = "zoomIn"
                        case .zoomOut:
                            lastZoomAction = "zoomOut"
                        case .reset:
                            lastZoomAction = "reset"
                        }
                    },
                    onPaneKeyboardShortcut: { action in
                        paneShortcutActionCount += 1
                        lastPaneShortcutAction = String(describing: action)
                        if action == .closeFocusedPane {
                            requestPaneCloseConfirmation()
                        }
                    },
                    onPaneFocus: {
                        paneFocusActionCount += 1
                    }
                )
                .terminalKeyboardAvoidance(
                    focusedPaneId: Self.paneId,
                    paneIds: [Self.paneId],
                    terminalSurfaceChange: terminalView.map {
                        .registered(
                            paneId: Self.paneId,
                            surfaceIdentity: ObjectIdentifier($0)
                        )
                    },
                    terminalProvider: { _ in terminalView },
                    keyboardCoordinator: keyboardCoordinator,
                    enabledOverride: preservesTerminalSize,
                    usesSimulatedKeyboardGeometry: simulatesKeyboardFrames
                )
                .terminalKeyboardAvoidance(
                    focusedPaneId: Self.paneId,
                    paneIds: [Self.paneId],
                    terminalSurfaceChange: terminalView.map {
                        .registered(
                            paneId: Self.paneId,
                            surfaceIdentity: ObjectIdentifier($0)
                        )
                    },
                    terminalProvider: { _ in terminalView },
                    keyboardCoordinator: keyboardCoordinator,
                    scope: .container,
                    enabledOverride: preservesTerminalSize,
                    usesSimulatedKeyboardGeometry: simulatesKeyboardFrames
                )
                .ignoresSafeArea(.container)
                .accessibilityIdentifier("vvterm.keyboardTest.container")
            } else {
                nonTerminalSurface
            }

            if simulatesPrivacyShield {
                Color.black
                    .opacity(0.55)
                    .ignoresSafeArea()
                    .accessibilityIdentifier("vvterm.keyboardTest.privacyShield")
            }

            floatingInputControl

            if voicePresentation.showsRecordingPanel {
                VoiceRecordingView(
                    audioService: voiceInputRuntimeStore.runtime(for: Self.paneId).audioService,
                    onStop: finishVoiceTest,
                    onCancel: cancelVoiceTest,
                    isProcessing: floatingVoiceOperation.isProcessing
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(terminalReady ? "ready=true" : "ready=false")
                    .accessibilityIdentifier("vvterm.keyboardTest.ready")
                Text(diagnostics)
                    .accessibilityIdentifier("vvterm.keyboardTest.diagnostics")
                    .lineLimit(6)
            }
            .font(.system(size: 10, weight: .regular, design: .monospaced))
            .foregroundStyle(.white)
            .padding(8)
            .background(.black.opacity(0.72))
            .allowsHitTesting(false)
            .accessibilityElement(children: .contain)

            VStack(alignment: .trailing, spacing: 6) {
                inputControls
                lifecycleControls
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.black.opacity(0.72))
            .foregroundStyle(.white)
            .clipShape(Capsule())
            .frame(maxWidth: .infinity, alignment: .topTrailing)
            .padding(8)
        }
        .background(Color.black)
        .modifier(TerminalLinkConfirmationModifier(coordinator: linkCoordinator, isActive: showsTerminal))
        .environment(\.openURL, OpenURLAction { url in
            openedLink = url
            return .handled
        })
        .terminalCloseConfirmationAlert(
            isPresented: $showingPaneCloseConfirmation,
            message: String(localized: "The SSH connection will be terminated."),
            onCancel: {
                lastPaneCloseDialogAction = "cancel"
            },
            onClose: {
                lastPaneCloseDialogAction = "close"
            }
        )
        .onChange(of: showingPaneCloseConfirmation) { _ in
            applyRouteActivation(.foregroundActive)
        }
        .fullScreenCover(isPresented: $showingViewportCover) {
            Button("Return to Terminal") {
                showingViewportCover = false
            }
            .accessibilityIdentifier("vvterm.keyboardTest.cover.close")
        }
        .sheet(isPresented: $showingSettings, onDismiss: {
            applyRouteActivation(.foregroundActive)
        }) {
            NavigationStack {
                List {
                    Section("Terminal") {
                        Text("Keyboard settings")
                    }
                }
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close") {
                            showingSettings = false
                        }
                        .accessibilityIdentifier("vvterm.keyboardTest.settings.close")
                    }
                }
            }
            .accessibilityIdentifier("vvterm.keyboardTest.settings.sheet")
        }
        .task {
            ghosttyApp.startIfNeeded()
        }
        .task(id: terminalReady) {
            guard terminalReady else { return }
            terminalView?.onVoiceButtonTapped = { style in toggleVoiceTest(style: style) }
            terminalView?.showsVoiceAccessoryButton = true
            await configureLifecycleHarness()
            if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-selection-bottom-redraws"), let terminalView {
                for frame in 0..<600 {
                    guard !Task.isCancelled else { return }
                    let rows = Int(terminalView.terminalSize()?.rows ?? 3)
                    let footer = frame.isMultiple(of: 2) ? "" : "Footer animation \(frame % 10)"
                    let output = "\u{1B}[\(max(1, rows - 2));1Hselected text above footer\u{1B}[\(max(1, rows - 1));1H\u{1B}[2K\(footer)"
                    guard await terminalView.receiveTerminalOutput(Data(output.utf8)) else { return }
                    selectionRedraws += 1
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
            }
            if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-selection-redraws"), let terminalView {
                for frame in 0..<600 {
                    guard !Task.isCancelled else { return }
                    // Change an unrelated visible row, as a TUI status line does.
                    let output = "\u{1B}7\u{1B}[2;1H\u{1B}[2KStatus \(frame)\u{1B}8"
                    guard await terminalView.receiveTerminalOutput(Data(output.utf8)) else { return }
                    selectionRedraws += 1
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
            }
        }
        .task(id: selectionOutputRequestID) {
            guard selectionOutputRequestID > 0, let terminalView else { return }
            selectionOutputRows = 0
            for row in 0..<80 {
                guard !Task.isCancelled else { return }
                let output = "live output \(row) " + String(repeating: "x", count: row % 30) + "\r\n"
                guard await terminalView.receiveTerminalOutput(Data(output.utf8)) else { return }
                selectionOutputRows += 1
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        .task(id: outputBurstRequestID) {
            guard outputBurstRequestID > 0, let terminalView else { return }
            if await terminalView.receiveTerminalOutput(Self.terminalResponseBurst) {
                completedOutputBurstCount += 1
            }
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active:
                if lifecycleStatus == .background {
                    resumeLifecycleHarnessAfterForeground()
                } else {
                    lifecycleStatus = .connected
                    applyRouteActivation(.foregroundActive)
                }
            case .inactive:
                if lifecycleStatus != .background {
                    lifecycleStatus = .inactive
                }
                applyRouteActivation(.foregroundInactive)
            case .background:
                lifecycleStatus = .background
                applyRouteActivation(.background)
            @unknown default:
                lifecycleStatus = .background
                applyRouteActivation(.background)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { notification in
            handleSceneWillDeactivate(notification)
        }
        .onReceive(diagnosticTimer) { _ in
            if simulatesTerminalMetadataChurn {
                let updateCount = terminalMetadataChurn.next()
                tabManager.updatePaneTitle(
                    Self.paneId,
                    rawTitle: "Metadata \(updateCount)"
                )
                tabManager.updatePaneWorkingDirectory(
                    Self.paneId,
                    rawDirectory: "/tmp/metadata-\(updateCount)"
                )
            }
            refreshDiagnostics()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            noteKeyboardFrame(note)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            noteKeyboardFrame(note)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            noteKeyboardHidden()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            noteKeyboardHidden()
        }
    }
}
#endif
