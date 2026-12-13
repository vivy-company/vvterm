#if os(iOS) && DEBUG
import SwiftUI

struct NoticeConnectingHarness: View {
    private let connectionAttemptID = UUID()

    var body: some View {
        terminalBackdrop {
            TerminalConnectionStatusView(
                presentation: .connecting(serverName: "production"),
                connectionAttemptID: connectionAttemptID,
                surfaceStyle: terminalSurfaceStyle,
                isActive: true,
                onRetry: {},
                onTrustNewHostKey: {}
            )
        }
        .safeAreaInset(edge: .trailing, spacing: 0) {
            if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-notice-control-rail") {
                Color.gray.frame(width: 80)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Control rail")
                    .accessibilityIdentifier("vvterm.noticeTest.controlRail")
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct NoticeReconnectBannerHarness: View {
    private let reconnectNotice = NoticeItem(
        id: "notice-reconnect-preview",
        lane: .topBanner,
        level: .warning,
        leading: .activity,
        message: "Reconnecting (attempt 2)...",
        lifetime: .persistent
    )

    var body: some View {
        NoticeHost(
            topBanner: reconnectNotice,
            bannerSurfaceStyle: terminalSurfaceStyle
        ) {
            terminalBackdrop { EmptyView() }
        }
        .accessibilityIdentifier("vvterm.noticeTest.reconnectBanner")
        .preferredColorScheme(.dark)
    }
}

let terminalSurfaceStyle = NoticeSurfaceStyle.terminal(
    backgroundColor: Color(red: 0.035, green: 0.045, blue: 0.055),
    foregroundColor: .white
)

func terminalBackdrop<Overlay: View>(
    @ViewBuilder overlay: () -> Overlay = { EmptyView() }
) -> some View {
    ZStack {
        Color(red: 0.035, green: 0.045, blue: 0.055)
            .ignoresSafeArea()

        VStack(alignment: .leading, spacing: 8) {
            Text("$ ssh production")
            Text("Waiting for session...")
        }
        .font(.system(.body, design: .monospaced))
        .foregroundStyle(Color.white.opacity(0.5))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(24)

        overlay()
    }
}

struct NoticeConnectionStatusHarness: View {
    enum Scenario {
        case failure
        case disconnected
        case hostKeyFailure

        var presentation: TerminalConnectionStatusPresentation {
            switch self {
            case .failure:
                return .failed(
                    message: "Connection timed out. Please retry.",
                    allowsHostKeyReplacement: false
                )
            case .disconnected:
                return .disconnected(message: "The remote session ended.")
            case .hostKeyFailure:
                return .failed(
                    message: "Host key verification failed.",
                    allowsHostKeyReplacement: true
                )
            }
        }
    }

    let scenario: Scenario

    @State private var path = ["terminal"]
    @State private var presentation: TerminalConnectionStatusPresentation
    @State private var connectionAttemptID = UUID()

    init(scenario: Scenario) {
        self.scenario = scenario
        _presentation = State(initialValue: scenario.presentation)
    }

    var body: some View {
        NavigationStack(path: $path) {
            Text("Server List")
                .accessibilityIdentifier("vvterm.noticeTest.serverList")
                .navigationTitle("Servers")
                .navigationDestination(for: String.self) { _ in
                    terminalBackdrop {
                        TerminalConnectionStatusView(
                            presentation: presentation,
                            connectionAttemptID: connectionAttemptID,
                            surfaceStyle: terminalSurfaceStyle,
                            isActive: true,
                            onRetry: retry,
                            onTrustNewHostKey: {}
                        )
                    }
                    .navigationTitle("Terminal")
                    .navigationBarTitleDisplayMode(.inline)
                    .navigationBarBackButtonHidden(true)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Button {
                                path.removeLast()
                            } label: {
                                Label("Back", systemImage: "chevron.left")
                            }
                            .accessibilityIdentifier("vvterm.noticeTest.back")
                        }
                    }
                }
        }
        .accessibilityIdentifier("vvterm.noticeTest.connectionStatus")
        .preferredColorScheme(.dark)
    }

    private func retry() {
        connectionAttemptID = UUID()
        presentation = .connecting(serverName: "production")

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            presentation = scenario.presentation
        }
    }
}

struct NoticeFilesPreviewHarness: View {
    @State private var showsPreview = false
    @StateObject private var noticeHost = NoticeHostModel()

    var body: some View {
        NavigationStack {
            List {
                Button {
                    showsPreview = true
                } label: {
                    Label("report.pdf", systemImage: "doc.richtext")
                }
                .accessibilityIdentifier("vvterm.noticeTest.filesEntry")
            }
            .navigationTitle("Files")
            .navigationDestination(isPresented: $showsPreview) {
                NoticeHost(bottomOperation: noticeHost.bottomOperation) {
                    ZStack {
                        Color(uiColor: .systemGroupedBackground)
                            .ignoresSafeArea()

                        VStack(spacing: 12) {
                            Image(systemName: "doc.richtext")
                                .font(.system(size: 42))
                            Text("report.pdf")
                                .font(.title3.weight(.semibold))
                            Text("Preview")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("vvterm.noticeTest.filesPreview")
                }
                .navigationTitle("report.pdf")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task {
            noticeHost.show(
                NoticeItem(
                    id: "notice-files-preview-download",
                    lane: .bottomOperation,
                    level: .info,
                    leading: .activity,
                    title: "Downloading",
                    message: "Preparing remote file.",
                    lifetime: .persistent
                )
            )
            showsPreview = true
        }
    }
}
#endif
