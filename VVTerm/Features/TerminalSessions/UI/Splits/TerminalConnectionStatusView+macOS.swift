#if os(macOS)
import SwiftUI

struct TerminalConnectionStatusView: View {
    let presentation: TerminalConnectionStatusPresentation
    let connectionAttemptID: UUID
    let surfaceStyle: NoticeSurfaceStyle
    let isActive: Bool
    let onRetry: () -> Void
    let onTrustNewHostKey: () -> Void

    @ViewBuilder
    var body: some View {
        switch presentation {
        case .hidden, .connecting:
            EmptyView()
        case .disconnected(let message):
            BlockingStatusView(surfaceStyle: surfaceStyle) {
                VStack(spacing: 16) {
                    Image(systemName: "bolt.slash")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Disconnected")
                        .foregroundStyle(.secondary)
                    if let message {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    Button("Reconnect", action: onRetry)
                        .noticeSecondaryButtonStyle()
                }
                .multilineTextAlignment(.center)
            }
        case .failed(let message, let allowsHostKeyReplacement):
            BlockingStatusView(surfaceStyle: surfaceStyle) {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.red)
                    Text("Connection Failed")
                        .font(.headline)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if allowsHostKeyReplacement {
                        Button("Trust New Host Key", action: onTrustNewHostKey)
                            .noticePrimaryButtonStyle()
                    }
                    Button("Retry", action: onRetry)
                        .noticeSecondaryButtonStyle()
                }
                .multilineTextAlignment(.center)
            }
        }
    }
}
#endif
