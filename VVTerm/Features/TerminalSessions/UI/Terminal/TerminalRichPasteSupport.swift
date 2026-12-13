import Foundation
import Combine
import OSLog
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor
final class TerminalRichPasteUIModel: ObservableObject {
    struct Prompt: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let previewImageData: Data?
        let uploadOnceAction: () -> Void
        let alwaysUploadAction: () -> Void
        let pasteTextAction: (() -> Void)?
        let cancelAction: () -> Void
    }

    struct Banner: Identifiable {
        enum Kind {
            case info
            case success
            case warning
            case error

            var icon: String {
                switch self {
                case .info:
                    return "info.circle.fill"
                case .success:
                    return "checkmark.circle.fill"
                case .warning:
                    return "exclamationmark.triangle.fill"
                case .error:
                    return "xmark.octagon.fill"
                }
            }

            var tint: Color {
                switch self {
                case .info:
                    return .blue
                case .success:
                    return .green
                case .warning:
                    return .orange
                case .error:
                    return .red
                }
            }
        }

        let id = UUID()
        let kind: Kind
        let message: String
    }

    @Published var prompt: Prompt?
    @Published var progressMessage: String?
    @Published var banner: Banner?

    private var bannerDismissTask: Task<Void, Never>?

    func present(prompt: Prompt) {
        self.prompt = prompt
    }

    func dismissPrompt() {
        prompt = nil
    }

    func setProgress(_ message: String?) {
        progressMessage = message
    }

    func showBanner(
        kind: Banner.Kind,
        message: String,
        autoDismissAfter: Duration? = .seconds(4)
    ) {
        bannerDismissTask?.cancel()
        let banner = Banner(kind: kind, message: message)
        self.banner = banner

        guard let autoDismissAfter else { return }
        bannerDismissTask = Task { [weak self] in
            try? await Task.sleep(for: autoDismissAfter)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self?.banner?.id == banner.id else { return }
                self?.banner = nil
            }
        }
    }

    func dismissBanner() {
        bannerDismissTask?.cancel()
        bannerDismissTask = nil
        banner = nil
    }

    deinit {
        bannerDismissTask?.cancel()
    }
}

extension TerminalRichPasteUIModel {
    var promptBinding: Binding<Prompt?> {
        Binding(
            get: { self.prompt },
            set: { prompt in
                guard prompt == nil, let currentPrompt = self.prompt else { return }
                self.dismissPrompt()
                currentPrompt.cancelAction()
            }
        )
    }

    var topBannerNotice: NoticeItem? {
        guard let banner else { return nil }

        return NoticeItem(
            id: "rich-paste-banner-\(banner.id.uuidString)",
            lane: .topBanner,
            level: banner.kind.noticeLevel,
            leading: .icon(banner.kind.icon),
            message: banner.message,
            dismissAction: { [weak self] in
                self?.dismissBanner()
            }
        )
    }

    var bottomOperationNotice: NoticeItem? {
        guard let progressMessage else { return nil }

        return NoticeItem(
            id: "rich-paste-progress",
            lane: .bottomOperation,
            level: .info,
            leading: .activity,
            title: String(localized: "Rich Paste"),
            message: progressMessage
        )
    }
}

private extension TerminalRichPasteUIModel.Banner.Kind {
    var noticeLevel: NoticeLevel {
        switch self {
        case .info:
            return .info
        case .success:
            return .success
        case .warning:
            return .warning
        case .error:
            return .error
        }
    }
}

private struct TerminalRichPastePromptModifier: ViewModifier {
    @ObservedObject var uiModel: TerminalRichPasteUIModel

    func body(content: Content) -> some View {
        content.sheet(item: uiModel.promptBinding) { prompt in
            TerminalRichPastePromptSheet(
                prompt: prompt,
                onUploadOnce: {
                    uiModel.dismissPrompt()
                    prompt.uploadOnceAction()
                },
                onAlwaysUpload: {
                    uiModel.dismissPrompt()
                    prompt.alwaysUploadAction()
                },
                onPasteText: prompt.pasteTextAction.map { pasteTextAction in
                    {
                        uiModel.dismissPrompt()
                        pasteTextAction()
                    }
                },
                onCancel: {
                    uiModel.dismissPrompt()
                    prompt.cancelAction()
                }
            )
            .adaptiveSoftScrollEdges()
        }
    }
}

extension View {
    func terminalRichPastePrompt(using uiModel: TerminalRichPasteUIModel) -> some View {
        modifier(TerminalRichPastePromptModifier(uiModel: uiModel))
    }
}

@MainActor
protocol TerminalRichPasteContext: AnyObject {
    var sessionId: UUID { get }
    var uiModel: TerminalRichPasteUIModel { get }

    func resolveConnectedSSHClient() async -> SSHClient?
    func pasteTextFromClipboard()
    func sendText(_ text: String)
}

@MainActor
final class TerminalRichPasteRuntime: TerminalRichPasteContext {
    let sessionId: UUID
    let uiModel: TerminalRichPasteUIModel

    let composer: TerminalComposerStore

    private var composerNoticeSubscription: AnyCancellable?
    private var cleanupNoticeSubscription: AnyCancellable?
    private let resolveConnectedSSHClientHandler: @MainActor () async -> SSHClient?
    private let pasteTextFromClipboardHandler: @MainActor () -> Void
    private let sendTextHandler: @MainActor (String) -> Void
    private lazy var controller = TerminalRichPasteController(
        context: self,
        coordinator: TerminalRichPasteCoordinator(sessionId: sessionId)
    )

    init(
        sessionId: UUID,
        uiModel: TerminalRichPasteUIModel,
        composer: TerminalComposerStore,
        resolveConnectedSSHClient: @escaping @MainActor () async -> SSHClient?,
        pasteTextFromClipboard: @escaping @MainActor () -> Void,
        sendText: @escaping @MainActor (String) -> Void
    ) {
        self.sessionId = sessionId
        self.uiModel = uiModel
        self.composer = composer
        self.resolveConnectedSSHClientHandler = resolveConnectedSSHClient
        self.pasteTextFromClipboardHandler = pasteTextFromClipboard
        self.sendTextHandler = sendText
        cleanupNoticeSubscription = composer.$cleanupError.compactMap { $0 }
            .sink { [weak uiModel, weak composer] message in
                guard composer?.mode == .direct else { return }
                uiModel?.showBanner(kind: .error, message: String(localized: "Could not remove remote attachments.") + " " + message)
            }
        composerNoticeSubscription = composer.$operation.combineLatest(composer.$mode)
            .sink { [weak uiModel] operation, mode in
                guard mode == .direct else { uiModel?.setProgress(nil); return }
                switch operation {
                case .loading:
                    uiModel?.setProgress(String(localized: "Loading Files"))
                case .uploading(_, let filename):
                    uiModel?.setProgress(String(format: String(localized: "Uploading %@"), filename))
                case .idle, .waitingForInput:
                    uiModel?.setProgress(nil)
                case .failed(let message):
                    uiModel?.setProgress(nil)
                    uiModel?.showBanner(kind: .error, message: message)
                }
            }
    }

    static func terminalPane(
        paneId: UUID,
        tabManager: TerminalTabManager,
        uiModel: TerminalRichPasteUIModel
    ) -> TerminalRichPasteRuntime {
        TerminalRichPasteRuntime(
            sessionId: paneId,
            uiModel: uiModel,
            composer: .terminalPane(paneId: paneId, tabManager: tabManager),
            resolveConnectedSSHClient: { [weak tabManager] in
                tabManager?.transportCoordinator.activeSSHRoute(for: paneId)?.client
            },
            pasteTextFromClipboard: { [weak tabManager] in
                tabManager?.terminalSurfaceStore
                    .surface(for: paneId)?
                    .pasteTextFromClipboard()
            },
            sendText: { [weak tabManager] text in
                tabManager?.terminalSurfaceStore.surface(for: paneId)?.sendText(text)
            }
        )
    }

    func install(on terminal: any TerminalSurface) {
        terminal.installRichPasteInterceptor { [weak self] in
            self?.controller.interceptPaste() ?? false
        }
    }

    func resolveConnectedSSHClient() async -> SSHClient? {
        await resolveConnectedSSHClientHandler()
    }

    func pasteTextFromClipboard() {
        pasteTextFromClipboardHandler()
    }

    func sendText(_ text: String) {
        sendTextHandler(text)
    }

    func cancel() {
        composer.tearDown()
        controller.cancel()
    }
}

/// Retains one rich-paste runtime for each live pane.
///
/// The store is intentionally not observable. Only the mounted pane observes
/// its own UI model, so hidden uploads do not invalidate terminal toolbars.
@MainActor
final class TerminalRichPasteRuntimeStore {
    private var runtimesByPaneID: [UUID: TerminalRichPasteRuntime] = [:]

    func runtime(
        for paneID: UUID,
        tabManager: TerminalTabManager
    ) -> TerminalRichPasteRuntime {
        if let runtime = runtimesByPaneID[paneID] {
            return runtime
        }

        let runtime = TerminalRichPasteRuntime.terminalPane(
            paneId: paneID,
            tabManager: tabManager,
            uiModel: TerminalRichPasteUIModel()
        )
        runtimesByPaneID[paneID] = runtime
        return runtime
    }

    func removePane(_ paneID: UUID) {
        runtimesByPaneID.removeValue(forKey: paneID)?.cancel()
    }

    func removeAll() {
        let runtimes = Array(runtimesByPaneID.values)
        runtimesByPaneID.removeAll(keepingCapacity: false)
        runtimes.forEach { $0.cancel() }
    }

    func inputMode(for paneID: UUID) -> TerminalInputMode {
        runtimesByPaneID[paneID]?.composer.mode ?? .direct
    }

    var runtimeCount: Int {
        runtimesByPaneID.count
    }

    isolated deinit {
        runtimesByPaneID.values.forEach { $0.cancel() }
    }
}
