#if os(iOS) && DEBUG
import SwiftUI

struct NoticePresentationUITestHarness: View {
    private var connectionStatusScenario: NoticeConnectionStatusHarness.Scenario {
        let arguments = Foundation.ProcessInfo.processInfo.arguments
        if arguments.contains("--vvterm-ui-test-notice-disconnected") {
            return .disconnected
        }
        if arguments.contains("--vvterm-ui-test-notice-host-key") {
            return .hostKeyFailure
        }
        return .failure
    }

    private var showsFilesPreviewScenario: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-notice-files-preview")
    }

    private var showsConnectingScenario: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-notice-connecting")
    }

    private var showsReconnectBannerScenario: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-notice-reconnect-banner")
    }

    private var showsOperationStackScenario: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-notice-operation-stack")
    }

    private var showsDiagnosticDetailScenario: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-notice-diagnostics")
    }

    private var showsConnectionBannerHandoffScenario: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-connection-banner-handoff")
    }

    private var showsInactiveConnectionBannerScenario: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-inactive-connection-banner")
    }

    @ViewBuilder
    var body: some View {
        if showsFilesPreviewScenario {
            NoticeFilesPreviewHarness()
        } else if showsDiagnosticDetailScenario {
            NoticeDiagnosticDetailHarness()
        } else if showsConnectingScenario {
            NoticeConnectingHarness()
        } else if showsReconnectBannerScenario {
            NoticeReconnectBannerHarness()
        } else if showsOperationStackScenario {
            NoticeOperationStackHarness()
        } else if showsConnectionBannerHandoffScenario {
            ConnectionBannerHandoffHarness()
        } else if showsInactiveConnectionBannerScenario {
            InactiveConnectionBannerHarness()
        } else {
            NoticeConnectionStatusHarness(scenario: connectionStatusScenario)
        }
    }
}

private struct NoticeDiagnosticDetailHarness: View {
    @State private var isVisible = true

    private var diagnosticNotice: NoticeItem? {
        guard isVisible else { return nil }
        return NoticeItem(
            id: "notice-mosh-diagnostic-preview",
            lane: .topBanner,
            level: .warning,
            leading: .icon("arrow.trianglehead.2.clockwise"),
            message: "Using SSH fallback for this session (the Mosh UDP connection timed out).",
            detail: (0..<24).map { index in
                "stage_\(index)=privacy-safe diagnostic detail for a long localized layout"
            }.joined(separator: "\n"),
            dismissAction: { isVisible = false }
        )
    }

    var body: some View {
        NoticeHost(topBanner: diagnosticNotice) {
            terminalBackdrop { EmptyView() }
        }
        .preferredColorScheme(.dark)
    }
}

private struct InactiveConnectionBannerHarness: View {
    private let connectionAttemptID = UUID()

    var body: some View {
        terminalBackdrop {
            ZStack {
                TerminalConnectionStatusView(
                    presentation: .connecting(serverName: "inactive split"),
                    connectionAttemptID: connectionAttemptID,
                    surfaceStyle: terminalSurfaceStyle,
                    isActive: false,
                    onRetry: {},
                    onTrustNewHostKey: {}
                )

                TerminalConnectionStatusView(
                    presentation: .hidden,
                    connectionAttemptID: connectionAttemptID,
                    surfaceStyle: terminalSurfaceStyle,
                    isActive: true,
                    onRetry: {},
                    onTrustNewHostKey: {}
                )
            }
        }
        .accessibilityIdentifier("vvterm.noticeTest.inactiveConnectionBanner")
        .preferredColorScheme(.dark)
    }
}

private struct ConnectionBannerHandoffHarness: View {
    @State private var remoteSessionPrompt: RemoteSessionAttachPrompt?

    private let paneId = UUID()
    private let connectionAttemptID = UUID()

    var body: some View {
        terminalBackdrop {
            TerminalConnectionStatusView(
                presentation: remoteSessionPrompt == nil
                    ? .connecting(serverName: "production")
                    : .hidden,
                connectionAttemptID: connectionAttemptID,
                surfaceStyle: terminalSurfaceStyle,
                isActive: true,
                onRetry: {},
                onTrustNewHostKey: {}
            )
        }
        .sheet(item: $remoteSessionPrompt) { prompt in
            RemoteSessionAttachPromptSheet(prompt: prompt) { _ in remoteSessionPrompt = nil }
        }
        .task {
            if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-rex-picker") {
                let terminals = (1...18).compactMap { index -> RexRemoteSessionBackend.Choice? in
                    guard let id = try? RemoteSessionIdentifier(
                        backendIdentifier: .rex, validating: "session:build/block:example\(index)"
                    ) else { return nil }
                    return .init(id: id, window: "Tests", label: "Worker \(index)",
                                 program: index == 2 ? nil : "swift", title: index == 2 ? nil : "Compile sample \(index)")
                }
                remoteSessionPrompt = RemoteSessionAttachPrompt(
                    id: UUID(), paneId: paneId, backendIdentifier: .rex, backendName: "Rex",
                    existingSessions: [], allowsPlainShell: false,
                    rexSessions: [
                        .init(id: "session:empty", label: "Empty session", terminals: []),
                        .init(id: "session:build", label: "Build host", terminals: terminals)
                    ]
                )
                return
            }
            try? await Task.sleep(for: .seconds(3))
            remoteSessionPrompt = RemoteSessionAttachPrompt(
                id: UUID(),
                paneId: paneId,
                backendIdentifier: .tmux,
                backendName: "tmux",
                existingSessions: []
            )
        }
        .preferredColorScheme(.dark)
    }
}

private struct NoticeOperationStackHarness: View {
    @StateObject private var noticeHost = NoticeHostModel()

    var body: some View {
        NoticeHost(
            bottomOperations: noticeHost.bottomOperations,
            bottomInsetBehavior: .contentBottom
        ) {
            NavigationStack {
                List(0..<14, id: \.self) { index in
                    Label("Remote item \(index + 1)", systemImage: "folder.fill")
                }
                .navigationTitle("Files")
                .toolbar {
                    ToolbarItem(placement: .bottomBar) {
                        Button("Upload", systemImage: "arrow.up.doc") {}
                            .accessibilityIdentifier("vvterm.noticeTest.bottomToolbar")
                    }
                }
            }
        }
        .task {
            for index in 1...3 {
                noticeHost.show(
                    NoticeItem(
                        id: "notice-operation-stack-\(index)",
                        lane: .bottomOperation,
                        level: .info,
                        leading: .activity,
                        title: "Upload \(index)",
                        message: "Preparing files for upload.",
                        lifetime: .persistent
                    )
                )
            }
        }
    }
}
#endif
