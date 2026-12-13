#if os(iOS) && DEBUG
import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct TerminalComposerUITestContent: View {
    @ObservedObject var model: TerminalComposerUITestModel
    @ObservedObject var composer: TerminalComposerStore
    @ObservedObject var runtime: GhosttyRuntime
    @AppStorage(TerminalInputMode.preferenceKey) private var inputMode = TerminalInputMode.direct
    @State private var showsSettings = false

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                TerminalComposerMenuButton(composer: composer)
                if Foundation.ProcessInfo.processInfo.arguments.contains("--composer-fast-native-attachment") {
                    Button("Photos") { composer.attachmentSource = .photos }
                        .accessibilityIdentifier("composer.test.photos")
                }
                Button("Add fixtures") { model.addFixtures() }.accessibilityIdentifier("composer.test.add")
                Button("Settings") {
                    model.keyboard.deactivateInputImmediately(reason: .routeModal)
                    showsSettings = true
                }.accessibilityIdentifier("composer.test.settings")
                Button("Find") { model.terminal?.showFindNavigator() }
                Menu {
                    Button("Keyboard") { model.keyboard.userRequestedKeyboardCommand() }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityIdentifier("composer.test.menu")
            }
            if !Foundation.ProcessInfo.processInfo.arguments.contains("--composer-keyboard-diagnostics") {
                HStack {
                    Button(model.failUpload ? "Uploads fail" : "Uploads succeed") { model.failUpload.toggle() }
                        .accessibilityIdentifier("composer.test.fail")
                    Toggle("Attachment button", isOn: $model.attachmentButtonEnabled).accessibilityIdentifier("composer.test.visibility")
                }
                Button("Toggle voice availability") {
                    model.voiceButtonEnabled.toggle()
                    if !model.voiceButtonEnabled { model.voicePhase = .idle }
                }
                .accessibilityIdentifier("composer.test.voice-availability")
                if model.pausesUploads {
                    Button("Finish uploads") { model.finishUploads() }
                }
                HStack {
                    Button("Disconnect") {
                        model.connected = false
                        model.keyboard.setPaneInputEligible(false, for: model.paneID)
                    }
                    Button("Voice state") {
                        switch model.voicePhase {
                        case .idle: model.voicePhase = .recording(operationID: UUID())
                        case .recording(let id): model.voicePhase = .processing(operationID: id)
                        case .starting, .processing: model.voicePhase = .idle
                        }
                    }.accessibilityIdentifier("composer.test.voice-state")
                    Button("Close") { model.keyboard.relinquishRouteOwnershipForNavigation() }
                    Button("Reconnect") {
                        model.connected = true
                        model.keyboard.setPaneInputEligible(true, for: model.paneID)
                    }
                }
                Text(model.recordingKeptEditor ? "Recording kept editor" : "No recording sample")
                    .accessibilityIdentifier("composer.test.recording-focus").font(.caption)
                Text(model.terminalTouchDiagnostic).accessibilityIdentifier("composer.test.terminal-touch").font(.caption)
            }
            if Foundation.ProcessInfo.processInfo.arguments.contains("--composer-keyboard-diagnostics") {
                TimelineView(.periodic(from: .now, by: 0.05)) { _ in
                    Text(model.terminal?.keyboardUITestDiagnostics(
                        keyboardVisible: model.keyboard.isSoftwareKeyboardVisible,
                        keyboardHeight: model.keyboard.softwareKeyboardEndFrame?.height ?? 0
                    ) ?? "terminal=missing")
                    .font(.system(size: 1))
                    .frame(height: 1)
                    .accessibilityIdentifier("composer.test.keyboard")
                }
            }
            if Foundation.ProcessInfo.processInfo.arguments.contains("--composer-content-fixture") {
                Button("Read selection") { model.sampleContent() }
                Text(model.contentDiagnostic).font(.caption)
                    .accessibilityIdentifier("composer.test.content")
            }
            Text(model.sent.isEmpty ? "No input sent" : model.sent)
                .accessibilityIdentifier("composer.test.sent")
                .font(.caption)
            Text(model.received.replacingOccurrences(of: "\r", with: "<CR>").replacingOccurrences(of: "\n", with: "<LF>").replacingOccurrences(of: "\t", with: "<TAB>"))
                .accessibilityIdentifier("composer.test.bytes")
                .font(.caption)
            if runtime.app != nil {
                ComposerTestSurface(model: model, runtime: runtime,
                                    isAttachmentPickerPresented: composer.isAttachmentPickerPresented)
                    .frame(minHeight: 70, maxHeight: .infinity)
            }
            if composer.mode == .chat {
                TerminalPaneComposerView(keyboard: model.keyboard, composer: composer, paneID: model.paneID, isActive: !showsSettings, acceptsInput: model.connected, voice: model.voiceButtonEnabled ? .init(
                    phase: model.voicePhase, audioLevel: 0.4, duration: 2,
                    toggle: {
                        if model.voicePhase.isActive {
                            model.voicePhase = .idle
                            composer.appendTranscription("Voice draft")
                        } else { model.voicePhase = .recording(operationID: UUID()) }
                    },
                    cancel: { model.voicePhase = .idle }
                ) : nil, accessorySnapshot: .init(profile: .defaultValue(lastWriterDeviceId: "composer-ui-test"),
                                                showsDismissKeyboardButton: true,
                                                showsAttachmentButton: model.attachmentButtonEnabled),
                   terminalProvider: { model.terminal })
            }
        }
        .terminalKeyboardAvoidance(
            focusedPaneId: model.paneID,
            paneIds: [model.paneID],
            terminalSurfaceChange: nil,
            terminalProvider: { _ in model.terminal },
            keyboardCoordinator: model.keyboard,
            scope: .container
        )
        .task(id: model.terminal.map(ObjectIdentifier.init)) { await model.seedContent() }
        .task(id: model.terminal.map(ObjectIdentifier.init)) {
            guard Foundation.ProcessInfo.processInfo.arguments.contains("--composer-stream-output"),
                  let terminal = model.terminal else { return }
            var tick = 0
            while !Task.isCancelled, tick < Int.max {
                tick += 1
                let output = "\u{1B}[2J\u{1B}[HStreaming output \(tick)\r\n"
                _ = await terminal.receiveTerminalOutput(Data(output.utf8))
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        .task(id: model.voicePhase) { await model.sampleRecordingEditor() }
        .modifier(TerminalLinkConfirmationModifier(coordinator: model.links, isActive: model.connected))
        .environment(\.openURL, OpenURLAction { url in
            model.sent = url.absoluteString
            return .handled
        })
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { notification in
            guard let scene = notification.object as? UIWindowScene,
                  scene === model.terminal?.window?.windowScene else { return }
            model.keyboard.activeTerminalSceneWillDeactivate(for: model.paneID)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { notification in
            guard let scene = notification.object as? UIWindowScene,
                  scene === model.terminal?.window?.windowScene else { return }
            model.keyboard.activeTerminalSceneDidActivate(for: model.paneID)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIWindow.didBecomeKeyNotification)) { notification in
            guard let window = notification.object as? UIWindow,
                  window === model.terminal?.window,
                  window.windowScene?.activationState == .foregroundActive else { return }
            model.keyboard.activeTerminalSceneDidActivate(for: model.paneID)
        }
        .onAppear { composer.setMode(inputMode) }
        .onChange(of: inputMode) { composer.setMode($0) }
        .sheet(isPresented: $showsSettings, onDismiss: {
            model.keyboard.setActivePane(model.paneID)
            model.keyboard.setViewActive(true)
        }) {
            NavigationStack {
                Form {
                    NavigationLink("Input Mode") { TerminalInputModeSettingsView() }
                }
                .toolbar { Button("Done") { showsSettings = false } }
            }
        }
        .background {
            TerminalAttachmentPicker(composer: composer, keyboard: model.keyboard,
                                     paneId: model.paneID, isActive: model.connected, onPasteText: { text in
                if composer.mode == .chat {
                    model.keyboard.insertComposerText(text, for: model.paneID)
                } else { model.terminal?.pasteTextFromClipboard() }
            })
        }
        .onPreferenceChange(TerminalRouteModalPresentationPreferenceKey.self) { presented in
            if presented {
                model.keyboard.deactivateInputImmediately(reason: .routeModal)
            } else {
                model.keyboard.setActivePane(model.paneID)
                model.keyboard.setViewActive(true)
                model.keyboard.activeTerminalContentDidBecomeVisible(for: model.paneID)
            }
        }
    }
}

private struct ComposerTestSurface: UIViewRepresentable {
    @ObservedObject var model: TerminalComposerUITestModel
    let runtime: GhosttyRuntime
    let isAttachmentPickerPresented: Bool
    @Environment(\.scenePhase) private var scenePhase

    func makeUIView(context: Context) -> GhosttyTerminalView {
        let terminal = GhosttyTerminalView(
            frame: CGRect(x: 0, y: 0, width: 390, height: 220), worktreePath: NSHomeDirectory(),
            ghosttyApp: runtime.app!, appWrapper: runtime, paneId: model.paneID.uuidString,
            terminalAccessoryInputSnapshot: snapshot, useCustomIO: true
        )
        terminal.acceptsTerminalInput = true
        terminal.accessibilityIdentifier = "composer.test.terminal"
        terminal.keyboardUITestSetHardwareKeyboardAttached(false)
        terminal.onReady = { [weak terminal, weak model] in
            guard let terminal, let model else { return }
            model.attach(terminal)
        }
        return terminal
    }

    func updateUIView(_ terminal: GhosttyTerminalView, context: Context) {
        terminal.applyTerminalAccessoryInputSnapshot(snapshot)
        switch TerminalRenderingPolicy.transition(
            terminalIsActive: !isAttachmentPickerPresented,
            sceneIsActive: TerminalSceneActivityPolicy.isActive(
                environmentIsActive: scenePhase == .active,
                windowSceneIsActive: terminal.window?.windowScene.map { $0.activationState == .foregroundActive }
            ),
            renderingIsPaused: terminal.isRenderingPaused
        ) {
        case .pause: terminal.pauseRendering()
        case .resume: terminal.resumeRendering()
        case .none: break
        }
    }

    private var snapshot: TerminalAccessoryInputSnapshot {
        .init(profile: .defaultValue(lastWriterDeviceId: "composer-ui-test"), showsDismissKeyboardButton: true,
              showsAttachmentButton: model.attachmentButtonEnabled)
    }
}
#endif
