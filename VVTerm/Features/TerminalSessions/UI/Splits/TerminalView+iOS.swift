#if os(iOS)
import Combine
import Foundation
import SwiftUI
import UIKit

nonisolated enum TerminalRenderingTransition: Equatable, Sendable {
    case none
    case pause
    case resume
}

nonisolated enum TerminalRenderingPolicy {
    static func transition(
        terminalIsActive: Bool,
        sceneIsActive: Bool,
        renderingIsPaused: Bool
    ) -> TerminalRenderingTransition {
        if terminalIsActive && sceneIsActive {
            return renderingIsPaused ? .resume : .none
        }
        return renderingIsPaused ? .none : .pause
    }
}

/// Wraps a remote connection and Ghostty terminal for a pane on iOS/iPadOS.
struct RemoteTerminalPaneWrapper: View {
    let paneId: UUID
    let server: Server
    let credentials: ServerCredentials
    let tabManager: TerminalTabManager
    let isActive: Bool
    let terminalContextMenuActions: TerminalContextMenuActions
    let onPaneKeyboardShortcut: (TerminalSplitCommand) -> Void
    let onProcessExit: () -> Void
    let onReady: () -> Void
    let onOpenLink: (URL) -> Void
    let showsVoiceAccessoryButton: Bool
    let onVoiceTrigger: ((TerminalVoicePresentationState.RecordingStyle) -> Void)?
    let onSceneActivation: () -> Void

    let acceptsInput: Bool
    let isPaneFocused: Bool
    let composerVoice: TerminalComposerVoiceInput?
    @ObservedObject var composer: TerminalComposerStore
    @AppStorage(TerminalInputMode.preferenceKey) private var inputMode = TerminalInputMode.direct
    @AppStorage("terminalAttachmentButtonEnabled") private var attachmentButtonEnabled = true

    @EnvironmentObject private var terminalAccessoryPreferencesManager: TerminalAccessoryPreferencesManager
    @AppStorage("terminalKeyboardDismissButtonEnabled") private var keyboardDismissButtonEnabled = true

    private var terminalAccessoryInputSnapshot: TerminalAccessoryInputSnapshot {
        TerminalAccessoryInputSnapshot(
            profile: terminalAccessoryPreferencesManager.profile,
            showsDismissKeyboardButton: keyboardDismissButtonEnabled,
            showsAttachmentButton: attachmentButtonEnabled
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                RemoteTerminalPaneRepresentable(
                    paneId: paneId,
                    server: server,
                    credentials: credentials,
                    tabManager: tabManager,
                    size: geometry.size,
                    isActive: isActive && !composer.isAttachmentPickerPresented,
                    terminalContextMenuActions: terminalContextMenuActions,
                    onPaneKeyboardShortcut: onPaneKeyboardShortcut,
                    onProcessExit: onProcessExit,
                    onReady: onReady,
                    onOpenLink: onOpenLink,
                    terminalAccessoryInputSnapshot: terminalAccessoryInputSnapshot,
                    showsVoiceAccessoryButton: showsVoiceAccessoryButton,
                    onVoiceTrigger: onVoiceTrigger
                )
                .background {
                    TerminalSceneActivationObserver(
                        onSceneActivation: handleSceneActivation
                    )
                    .allowsHitTesting(false)
                }
            }
            if composer.mode == .chat {
                TerminalPaneComposerView(
                    keyboard: tabManager.keyboardCoordinator,
                    composer: composer,
                    paneID: paneId,
                    isActive: isActive,
                    acceptsInput: acceptsInput,
                    voice: composerVoice,
                    retainsInactiveInput: !isActive && isPaneFocused,
                    accessorySnapshot: terminalAccessoryInputSnapshot,
                    terminalProvider: { tabManager.terminalSurfaceStore.ghosttySurface(for: paneId) }
                )
            }
        }
        .onAppear { composer.setMode(inputMode) }
        .onChange(of: inputMode) { mode in
            if composerVoice?.phase.isActive == true { composerVoice?.cancel() }
            composer.setMode(mode)
        }
        .background {
            TerminalAttachmentPicker(composer: composer, keyboard: tabManager.keyboardCoordinator,
                                     paneId: paneId, isActive: isActive, onPasteText: { text in
                guard tabManager.keyboardCoordinator.canSubmitComposedInput(for: paneId) else { return }
                if composer.mode == .chat {
                    tabManager.keyboardCoordinator.insertComposerText(text, for: paneId)
                } else {
                    tabManager.terminalSurfaceStore.ghosttySurface(for: paneId)?.pasteTextFromClipboard()
                }
            })
        }
        .onChange(of: isActive) { active in
            if !active { composer.attachmentSource = nil }
        }
    }

    private func handleSceneActivation(_ activatedScene: UIScene) {
        // A SwiftUI wrapper can briefly outlive registry ownership. Never let
        // that stale wrapper resume or reconnect a terminal now hosted by
        // another scene.
        guard let terminal = tabManager.terminalSurfaceStore.ghosttySurface(for: paneId),
              let terminalScene = terminal.window?.windowScene,
              terminalScene === activatedScene else { return }

        if TerminalRenderingPolicy.transition(
            terminalIsActive: isActive && !composer.isAttachmentPickerPresented,
            sceneIsActive: terminalScene.activationState == .foregroundActive,
            renderingIsPaused: terminal.isRenderingPaused
        ) == .resume {
            terminal.resumeRendering()
        }
        onSceneActivation()
    }
}

private struct TerminalSceneActivationObserver: UIViewRepresentable {
    let onSceneActivation: (UIScene) -> Void

    func makeUIView(context: Context) -> TerminalSceneActivationView {
        TerminalSceneActivationView(onSceneActivation: onSceneActivation)
    }

    func updateUIView(_ view: TerminalSceneActivationView, context: Context) {
        view.onSceneActivation = onSceneActivation
    }
}

private final class TerminalSceneActivationView: UIView {
    var onSceneActivation: (UIScene) -> Void

    init(onSceneActivation: @escaping (UIScene) -> Void) {
        self.onSceneActivation = onSceneActivation
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sceneDidActivate(_:)),
            name: UIScene.didActivateNotification,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        guard let activatedScene = notification.object as? UIScene,
              activatedScene === window?.windowScene else { return }
        Task { @MainActor [weak self, weak activatedScene] in
            guard let self, let activatedScene,
                  activatedScene === self.window?.windowScene else { return }
            self.onSceneActivation(activatedScene)
        }
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
    }
}
#endif
