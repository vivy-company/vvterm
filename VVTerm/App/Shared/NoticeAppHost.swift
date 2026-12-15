import Combine
import SwiftUI

extension Notification.Name {
    nonisolated static let classicalSSHKeyExchange = Notification.Name("vvterm.classicalSSHKeyExchange")
}

extension NoticeItem {
    static func classicalSSH(host: String, privacyModeEnabled: Bool, dismiss: @escaping () -> Void) -> Self {
        let address = SensitiveContentMask.value(host, privacyModeEnabled: privacyModeEnabled)
        return Self(
            id: "ssh-classical",
            lane: .topBanner,
            level: .warning,
            leading: .icon("exclamationmark.shield"),
            message: String(format: String(localized: "SSH did not use post-quantum key exchange with %@."), address),
            dismissAction: dismiss
        )
    }
}

struct NoticeAppHost<Content: View>: View {
    @Environment(\.privacyModeEnabled) private var privacyModeEnabled
    @EnvironmentObject private var sshKeys: SSHKeySettingsCoordinator
    @State private var protectionFailed = false
    @State private var classicalHost: String?
    @ObservedObject private var networkMonitor: NetworkMonitor
    let content: Content

    init(networkMonitor: NetworkMonitor, @ViewBuilder content: () -> Content) {
        self.networkMonitor = networkMonitor
        self.content = content()
    }

    private var topBannerNotice: NoticeItem? {
        if protectionFailed {
            return NoticeItem(
                id: "ssh-protection",
                lane: .topBanner,
                level: .error,
                message: String(localized: "Could not encrypt all saved SSH keys. Check Keychain and restart VVTerm."),
                dismissAction: { protectionFailed = false }
            )
        }
        if !networkMonitor.isOffline {
            guard let classicalHost else { return nil }
            return .classicalSSH(host: classicalHost, privacyModeEnabled: privacyModeEnabled) {
                self.classicalHost = nil
            }
        }

        return NoticeItem(
            id: "app-offline",
            lane: .topBanner,
            level: .warning,
            leading: .icon("wifi.slash"),
            title: String(localized: "Offline"),
            message: String(localized: "No network connection. Network-dependent features are paused.")
        )
    }

    var body: some View {
        NoticeHost(topBanner: topBannerNotice, topInsetBehavior: .safeAreaTop) {
            content
        }
        .task {
            do {
                try await sshKeys.protectLegacyKeys()
            } catch is CancellationError {
                return
            } catch {
                protectionFailed = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .classicalSSHKeyExchange).receive(on: RunLoop.main)) {
            classicalHost = $0.object as? String
        }
        .animation(.easeInOut(duration: 0.2), value: networkMonitor.readiness)
    }
}
