import Foundation
import Combine
import OSLog
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

@MainActor
final class TerminalRichPasteController {
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "VVTerm", category: "TerminalRichPaste")
    private weak var context: (any TerminalRichPasteContext)?
    private let coordinator: TerminalRichPasteCoordinator
    private var activePasteTask: Task<Void, Never>?
    private var activePasteTaskID: UUID?

    init(
        context: any TerminalRichPasteContext,
        coordinator: TerminalRichPasteCoordinator
    ) {
        self.context = context
        self.coordinator = coordinator
    }

    func interceptPaste() -> Bool {
        guard let context else { return false }
        let settings = RichClipboardSettings()
        guard settings.isImagePasteEnabled else { return false }

        let snapshot = Clipboard.snapshot()
        guard snapshot.hasImage else { return false }
        logger.info(
            "Intercepted rich paste [session: \(context.sessionId.uuidString, privacy: .public)] [mode: \(settings.imagePasteBehavior.rawValue, privacy: .public)] [bytes: \(snapshot.image?.sizeBytes ?? 0)]"
        )

        switch settings.imagePasteBehavior {
        case .disabled:
            return false
        case .askOnce:
            Task { @MainActor [weak self] in
                self?.presentPrompt(for: snapshot, settings: settings)
            }
            return true
        case .automatic:
            Task { @MainActor [weak self] in
                self?.startRichPaste(with: snapshot, settings: settings)
            }
            return true
        }
    }

    private func presentPrompt(for snapshot: ClipboardSnapshot, settings: RichClipboardSettings) {
        guard let context else { return }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let sizeLabel = formatter.string(fromByteCount: Int64(snapshot.image?.sizeBytes ?? 0))
        let message = String(
            format: String(localized: "Upload this %@ image and paste its path?"),
            sizeLabel
        )

        logger.info(
            "Presenting rich paste prompt [session: \(context.sessionId.uuidString, privacy: .public)] [bytes: \(snapshot.image?.sizeBytes ?? 0)]"
        )
        context.uiModel.present(
            prompt: .init(
                title: String(localized: "Paste image"),
                message: message,
                previewImageData: snapshot.image?.data,
                uploadOnceAction: { [weak self] in
                    self?.startRichPaste(with: snapshot, settings: settings)
                },
                alwaysUploadAction: { [weak self] in
                    self?.rememberAutomaticImagePaste()
                    self?.startRichPaste(with: snapshot, settings: settings)
                },
                pasteTextAction: snapshot.hasText ? { [weak self] in
                    self?.pasteTextFromClipboard()
                } : nil,
                cancelAction: { }
            )
        )
    }

    private func rememberAutomaticImagePaste() {
        RichClipboardSettings.persistImagePasteBehavior(.automatic)
    }

    private func startRichPaste(with snapshot: ClipboardSnapshot, settings: RichClipboardSettings) {
        guard let context else { return }
        guard let image = snapshot.image else { return }
        logger.info(
            "Starting rich paste [session: \(context.sessionId.uuidString, privacy: .public)] [bytes: \(image.sizeBytes)]"
        )

        context.uiModel.dismissPrompt()
        context.uiModel.dismissBanner()
        activePasteTask?.cancel()
        let taskID = UUID()
        activePasteTaskID = taskID
        activePasteTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.activePasteTaskID == taskID {
                    self.activePasteTask = nil
                    self.activePasteTaskID = nil
                }
            }
            await self?.performRichPaste(image: image, settings: settings)
        }
    }

    private func pasteTextFromClipboard() {
        guard let context else { return }
        context.uiModel.dismissPrompt()
        context.uiModel.setProgress(nil)
        context.pasteTextFromClipboard()
    }

    private func performRichPaste(image: ClipboardImagePayload, settings: RichClipboardSettings) async {
        guard let context else { return }
        logger.info(
            "Uploading clipboard image [session: \(context.sessionId.uuidString, privacy: .public)] [bytes: \(image.sizeBytes)] [format: \(image.suggestedExtension, privacy: .public)]"
        )

        guard let activeSSHClient = await context.resolveConnectedSSHClient() else {
            logger.warning(
                "Rich paste skipped because no active SSH client is available [session: \(context.sessionId.uuidString, privacy: .public)]"
            )
            context.uiModel.showBanner(
                kind: .error,
                message: String(localized: "Reconnect the terminal before uploading images."),
                autoDismissAfter: .seconds(6)
            )
            return
        }

        context.uiModel.setProgress(String(localized: "Uploading image to remote host..."))
        defer { context.uiModel.setProgress(nil) }

        do {
            let result = try await self.coordinator.performRichPaste(
                image: image,
                settings: settings,
                sshClient: activeSSHClient
            )
            self.handleResult(result)
        } catch is CancellationError {
            logger.info("Rich paste cancelled [session: \(context.sessionId.uuidString, privacy: .public)]")
            return
        } catch {
            logger.error(
                "Rich paste failed [session: \(context.sessionId.uuidString, privacy: .public)] [error: \(error.localizedDescription, privacy: .public)]"
            )
            let bannerMessage: String
            if let sshError = error as? SSHError, case .notConnected = sshError {
                bannerMessage = String(localized: "Reconnect the terminal before uploading images.")
            } else {
                bannerMessage = error.localizedDescription
            }
            context.uiModel.showBanner(
                kind: .error,
                message: bannerMessage,
                autoDismissAfter: .seconds(6)
            )
        }
    }

    private func handleResult(_ result: RichPasteUploadResult) {
        guard let context else { return }
        logger.info(
            "Rich paste uploaded remote path [session: \(context.sessionId.uuidString, privacy: .public)] [path: \(result.remotePath, privacy: .public)] [seeded: \(result.seededRemoteClipboard)]"
        )
        context.sendText(result.pastedPathToken)
    }

    func cancel() {
        activePasteTask?.cancel()
        activePasteTask = nil
        activePasteTaskID = nil
        context?.uiModel.dismissPrompt()
        context?.uiModel.setProgress(nil)
    }

    deinit {
        activePasteTask?.cancel()
    }
}
