import SwiftUI

// MARK: - Usage Indicator

struct UsageIndicator: View {
    let current: Int
    let limit: Int
    let label: String
    @Binding var showUpgrade: Bool

    var isAtLimit: Bool { current >= limit }

    var body: some View {
        HStack {
            Text(label)
                .font(.subheadline)

            Spacer()

            HStack(spacing: 4) {
                Text(String(format: String(localized: "%lld/%lld"), Int64(current), Int64(limit)))
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(isAtLimit ? .orange : .secondary)

                if isAtLimit {
                    Button {
                        showUpgrade = true
                    } label: {
                        ProBadge(compact: true)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Locked Item Alert (for downgraded users)

struct LockedItemAlert: ViewModifier {
    let itemType: ItemType
    let itemName: String
    @Binding var isPresented: Bool
    @EnvironmentObject var serverManager: ServerManager
    @State private var showUpgrade = false

    enum ItemType {
        case server
        case workspace

        var title: String {
            switch self {
            case .server: return String(localized: "Server Locked")
            case .workspace: return String(localized: "Workspace Locked")
            }
        }

        func message(serverLimit: Int) -> String {
            switch self {
            case .server:
                return String(
                    format: String(localized: "This server exceeds your free plan limit of %@. Renew your Pro subscription to access all your servers."),
                    FreeTierLimitPresentation.serverCountDescription(serverLimit)
                )
            case .workspace:
                return String(format: String(localized: "This workspace exceeds your free plan limit of %lld workspace. Renew your Pro subscription to access all your workspaces."), Int64(FreeTierLimits.maxWorkspaces))
            }
        }

        var paywallSource: PaywallSource {
            switch self {
            case .server: return .serverLimit
            case .workspace: return .workspaceLimit
            }
        }
    }

    func body(content: Content) -> some View {
        content
            .alert(itemType.title, isPresented: $isPresented) {
                Button("Renew Pro") {
                    showUpgrade = true
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(String(format: String(localized: "\"%@\" %@"), itemName, itemType.message(serverLimit: serverManager.freeServerLimit)))
            }
            .proUpgradePresentation(isPresented: $showUpgrade, source: itemType.paywallSource)
    }
}

extension View {
    func lockedItemAlert(_ itemType: LockedItemAlert.ItemType, itemName: String, isPresented: Binding<Bool>) -> some View {
        modifier(LockedItemAlert(itemType: itemType, itemName: itemName, isPresented: isPresented))
    }
}

// MARK: - Locked Overlay Badge

struct LockedBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "lock.fill")
                .font(.caption2)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.secondary.opacity(0.8), in: Capsule())
    }
}

// MARK: - Downgrade Banner (shown when user has locked items)

struct DowngradeBanner: View {
    let lockedServers: Int
    let lockedWorkspaces: Int
    let action: () -> Void

    var message: String {
        var parts: [String] = []
        if lockedServers > 0 {
            let serverText = lockedServers == 1
                ? LocalizedFormat.string("%lld server", lockedServers)
                : LocalizedFormat.string("%lld servers", lockedServers)
            parts.append(serverText)
        }
        if lockedWorkspaces > 0 {
            let workspaceText = lockedWorkspaces == 1
                ? LocalizedFormat.string("%lld workspace", lockedWorkspaces)
                : LocalizedFormat.string("%lld workspaces", lockedWorkspaces)
            parts.append(workspaceText)
        }
        let conjunction = String(localized: " and ")
        let joined = parts.joined(separator: conjunction)
        return String(format: String(localized: "%@ locked"), joined)
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.fill")
                .foregroundStyle(.orange)
                .font(.title3)

            VStack(alignment: .leading, spacing: 2) {
                Text("Subscription Expired")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Renew") {
                action()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
    }
}

// MARK: - Preview

#Preview("Pro Limit Banner") {
    ProLimitBanner(
        title: "Server Limit Reached",
        message: "Upgrade to Pro for unlimited servers"
    ) {}
    .padding()
}

#Preview("Pro Feature Lock") {
    ProFeatureLock(
        feature: "Custom Environments",
        description: "Create custom environments to organize your servers beyond Production, Staging, and Development.",
        showUpgrade: .constant(false)
    )
}

#Preview("Usage Indicator") {
    VStack(spacing: 16) {
        UsageIndicator(current: 2, limit: 3, label: "Servers", showUpgrade: .constant(false))
        UsageIndicator(current: 3, limit: 3, label: "Servers", showUpgrade: .constant(false))
    }
    .padding()
}
