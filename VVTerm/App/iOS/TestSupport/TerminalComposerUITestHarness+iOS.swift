#if os(iOS) && DEBUG
import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
final class TerminalComposerUITestModel: ObservableObject {
    let paneID = UUID()
    let keyboard: TerminalKeyboardCoordinator
    @Published var terminal: GhosttyTerminalView?
    @Published var sent = ""
    @Published var received = ""
    @Published var failUpload = false
    @Published var pausesUploads = Foundation.ProcessInfo.processInfo.arguments.contains("--composer-slow-upload")
    private var resumeUpload: CheckedContinuation<Void, Never>?

    func finishUploads() {
        pausesUploads = false
        resumeUpload?.resume()
        resumeUpload = nil
    }
    @Published var voiceButtonEnabled = true
    @Published var attachmentButtonEnabled = true
    @Published var connected = true
    @Published var recordingKeptEditor = false
    @Published var terminalTouchDiagnostic = "No terminal tap"
    @Published var contentDiagnostic = ""
    let links = TerminalLinkCoordinator()

    @Published var voicePhase = VoiceRecordingOperationCoordinator.Phase.idle

    lazy var composer: TerminalComposerStore = makeComposer()

    private func makeComposer() -> TerminalComposerStore {
        TerminalComposerStore(resolveRoute: { [weak self] in
            guard let self, self.connected else { throw TerminalAttachmentError.unavailable }
            return TerminalAttachmentRoute(upload: { [weak self] attachment in
                if let self, self.pausesUploads {
                    await withCheckedContinuation { self.resumeUpload = $0 }
                } else if !Foundation.ProcessInfo.processInfo.arguments.contains("--composer-fast-native-attachment") {
                    try await Task.sleep(for: .milliseconds(100))
                }
                if self?.failUpload == true { throw TerminalAttachmentError.unreadable }
                return RemoteClipboardUpload(remotePath: "/tmp/\(attachment.suggestedFilename)",
                                             pastedPathToken: "/tmp/\(attachment.suggestedFilename)",
                                             mimeType: attachment.mimeType, sizeBytes: attachment.sizeBytes)
            }, remove: { _ in })
        }, submit: { [weak self] text, action in
            guard let self, self.connected,
                  self.keyboard.canSubmitComposedInput(for: self.paneID), let terminal = self.terminal else {
                throw TerminalAttachmentError.unavailable
            }
            try terminal.sendComposedText(text, action: action)
            self.sent = text
        }, canSubmit: { [weak self] in
            guard let self else { return false }
            return self.keyboard.canSubmitComposedInput(for: self.paneID)
        }, modeChanged: { [weak self] _ in
            guard let self else { return }
            self.keyboard.composerModeDidChange(for: self.paneID)
        })
    }

    init(keyboard: TerminalKeyboardCoordinator) {
        self.keyboard = keyboard
        UserDefaults.standard.set(Foundation.ProcessInfo.processInfo.arguments.contains("--composer-accessory"),
                                  forKey: TerminalInputMode.chatAccessoryPreferenceKey)
        if Foundation.ProcessInfo.processInfo.arguments.contains("--composer-clipboard-text") {
            UIPasteboard.general.string = "clipboard text"
        }
        if !Foundation.ProcessInfo.processInfo.arguments.contains("--preserve-composer-actions") {
            UserDefaults.standard.removeObject(forKey: TerminalComposerSendActions.preferenceKey)
            UserDefaults.standard.removeObject(forKey: TerminalKeyboardOptions.preferenceKey)
        }
        if Foundation.ProcessInfo.processInfo.arguments.contains("--composer-text-fixture") {
            let action = TerminalComposerSendAction(name: "Review", steps: [
                .text("Review: "), .insertDraft, .text(" briefly"), .key(.enter, .none)
            ])
            UserDefaults.standard.set(try! TerminalComposerSendActions(actions: [action]).encoded(),
                                      forKey: TerminalComposerSendActions.preferenceKey)
        }
    }

    func attach(_ terminal: GhosttyTerminalView) {
        self.terminal = terminal
        keyboard.terminalProvider = { [weak self] id in
            guard let self, id == self.paneID else { return nil }
            return self.terminal
        }
        keyboard.inputModeProvider = { [weak self] _ in self?.composer.mode ?? .direct }
        terminal.setLifecycleCallbacks(.init(windowAttachmentChanged: { [weak self] attached in
            guard let self else { return }
            self.keyboard.setWindowAttached(attached, for: self.paneID)
        }, directTouch: { [weak self] isFocusTap in
            guard let self else { return }
            self.keyboard.directTouchOnTerminal(isFocusTap: isFocusTap)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self else { return }
                func responder(in view: UIView) -> UIView? {
                    if view.isFirstResponder { return view }
                    return view.subviews.lazy.compactMap { responder(in: $0) }.first
                }
                let current = self.terminal?.window.flatMap { responder(in: $0) }
                self.terminalTouchDiagnostic = "focusTap=\(isFocusTap) hidden=\(self.keyboard.isUserHidden) responder=\(current.map { String(describing: type(of: $0)) } ?? "none")"
            }
        }, keyboardAccessoryHideRequested: { [weak self] in
            self?.keyboard.userRequestedHide()
        }, hardwareKeyboardAttachmentChanged: { [weak self] in
            guard let self else { return }
            self.keyboard.hardwareKeyboardAttachmentDidChange(for: self.paneID)
        }, findNavigatorVisibilityChanged: { [weak self] active in
            guard let self else { return }
            self.keyboard.setFindNavigatorActive(active, for: self.paneID)
        }))
        terminal.writeCallback = { [weak self] data in
            DispatchQueue.main.async { self?.received += String(decoding: data, as: UTF8.self) }
        }
        terminal.setupWriteCallback()
        terminal.onOpenLink = links.request
        terminal.showsVoiceAccessoryButton = true
        terminal.onVoiceButtonTapped = { _ in }
        terminal.onAttachmentButtonTapped = { [weak self] source in self?.composer.attachmentSource = source }
        keyboard.setWindowAttached(terminal.window != nil, for: paneID)
        keyboard.setActivePane(paneID)
        keyboard.setPaneInputEligible(true, for: paneID)
        keyboard.setViewActive(true)
    }

    func seedContent() async {
        guard Foundation.ProcessInfo.processInfo.arguments.contains("--composer-content-fixture"),
              let terminal else { return }
        _ = await terminal.receiveTerminalOutput(Data("\u{1B}[2J\u{1B}[2;1Hone two three\r\nhttps://example.com/chat\r\n".utf8))
        guard !Task.isCancelled else { return }
        sampleContent()
    }

    func sampleContent() {
        guard let terminal else { return }
        // XCUITest's three-tap API uses an element's activation point.
        terminal.accessibilityActivationPoint = terminal.convert(
            CGPoint(x: terminal.cellSize.width * 5.5, y: terminal.cellSize.height * 1.5), to: nil
        )
        contentDiagnostic = "cellHeight=\(terminal.cellSize.height) cellWidth=\(terminal.cellSize.width) selection=\(terminal.currentSelectionText() ?? "none") terminalInput=\(terminal.isTerminalTextInputActive)"
    }

    func sampleRecordingEditor() async {
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled, voicePhase.isActive, let window = terminal?.window else { return }
        func findEditor(_ view: UIView) -> ComposerTextView? {
            if let editor = view as? ComposerTextView { return editor }
            return view.subviews.lazy.compactMap { findEditor($0) }.first
        }
        recordingKeptEditor = findEditor(window)?.isFirstResponder == true
    }

    func addFixtures() {
        let imageData = UIGraphicsImageRenderer(size: CGSize(width: 104, height: 104)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 104, height: 104))
        }.pngData()!
        composer.load {
            [TerminalAttachmentPayload(data: imageData, contentType: .png, suggestedFilename: "one.png"),
             TerminalAttachmentPayload(data: Data([2]), contentType: .pdf, suggestedFilename: "two.pdf")]
        }
    }
}

struct TerminalComposerUITestHarness: View {
    @EnvironmentObject var runtime: GhosttyRuntime
    @StateObject private var model: TerminalComposerUITestModel

    init(keyboard: TerminalKeyboardCoordinator) {
        _model = StateObject(wrappedValue: TerminalComposerUITestModel(keyboard: keyboard))
    }

    var body: some View {
        TerminalComposerUITestContent(model: model, composer: model.composer, runtime: runtime)
            .task { runtime.startIfNeeded() }
    }
}
#endif
