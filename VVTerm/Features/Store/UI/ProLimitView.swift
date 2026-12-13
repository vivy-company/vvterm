import SwiftUI

// MARK: - Pro Limit Banner

struct ProLimitBanner: View {
    let title: String
    let message: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "star.fill")
                .foregroundStyle(.orange)
                .font(.title3)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Upgrade") {
                action()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
    }
}

// MARK: - Pro Feature Lock

struct ProFeatureLock: View {
    let feature: String
    let description: String
    @Binding var showUpgrade: Bool

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill")
                .font(.largeTitle)
                .foregroundStyle(.secondary)

            Text(String(format: String(localized: "%@ is a Pro feature"), feature))
                .font(.headline)

            Text(description)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button {
                showUpgrade = true
            } label: {
                Label("Upgrade to Pro", systemImage: "star.fill")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Limit Reached Alert

struct LimitReachedAlert: ViewModifier {
    let limitType: LimitType
    @Binding var isPresented: Bool
    @EnvironmentObject var serverManager: ServerManager
    @State private var showUpgrade = false

    enum LimitType {
        case servers
        case workspaces
        case tabs
        case fileTabs

        var title: String {
            switch self {
            case .servers: return String(localized: "Server Limit Reached")
            case .workspaces: return String(localized: "Workspace Limit Reached")
            case .tabs: return String(localized: "Tab Limit Reached")
            case .fileTabs: return String(localized: "File Tab Limit Reached")
            }
        }

        func message(serverLimit: Int) -> String {
            switch self {
            case .servers:
                return String(
                    format: String(localized: "You've reached the free limit of %@. Pro unlocks unlimited servers, workspaces, simultaneous connections, and split panes."),
                    FreeTierLimitPresentation.serverCountDescription(serverLimit)
                )
            case .workspaces:
                return String(format: String(localized: "You've reached the free limit of %lld workspace. Pro unlocks unlimited workspaces, servers, simultaneous connections, and split panes."), Int64(FreeTierLimits.maxWorkspaces))
            case .tabs:
                return String(format: String(localized: "The free plan runs %lld connection at a time. Pro unlocks simultaneous connections, unlimited servers, and split panes."), Int64(FreeTierLimits.maxTabs))
            case .fileTabs:
                return String(localized: "The free plan opens 1 file tab at a time. Pro unlocks multiple file tabs, simultaneous connections, and unlimited servers.")
            }
        }

        var paywallSource: PaywallSource {
            switch self {
            case .servers: return .serverLimit
            case .workspaces: return .workspaceLimit
            case .tabs: return .tabLimit
            case .fileTabs: return .fileTabLimit
            }
        }
    }

    func body(content: Content) -> some View {
        content
            .alert(limitType.title, isPresented: $isPresented) {
                Button("Upgrade to Pro") {
                    showUpgrade = true
                }
                .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(limitType.message(serverLimit: serverManager.freeServerLimit))
            }
            .proUpgradePresentation(isPresented: $showUpgrade, source: limitType.paywallSource)
    }
}

extension View {
    func limitReachedAlert(_ limitType: LimitReachedAlert.LimitType, isPresented: Binding<Bool>) -> some View {
        modifier(LimitReachedAlert(limitType: limitType, isPresented: isPresented))
    }
}

// MARK: - Pro Feature Alert

struct ProFeatureAlert: ViewModifier {
    let title: String
    let message: String
    let source: PaywallSource
    @Binding var isPresented: Bool
    @State var showUpgrade = false

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: $isPresented) {
                Button("Upgrade to Pro") {
                    showUpgrade = true
                }
                .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(message)
            }
            .proUpgradePresentation(isPresented: $showUpgrade, source: source)
    }
}

extension View {
    func proFeatureAlert(title: String, message: String, source: PaywallSource = .general, isPresented: Binding<Bool>) -> some View {
        modifier(ProFeatureAlert(title: title, message: message, source: source, isPresented: isPresented))
    }

    func splitPaneProFeatureAlert(isPresented: Binding<Bool>) -> some View {
        proFeatureAlert(
            title: String(localized: "Split Panes"),
            message: String(localized: "Upgrade to Pro to split terminal panes"),
            source: .splitPane,
            isPresented: isPresented
        )
    }
}

// MARK: - Pro Badge

struct ProBadge: View {
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "star.fill")
                .font(compact ? .caption2 : .caption)
            if !compact {
                Text("PRO")
                    .font(.caption2)
                    .fontWeight(.bold)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, compact ? 4 : 6)
        .padding(.vertical, 2)
        .background(.orange, in: Capsule())
    }
}

// MARK: - Pro Gate View

struct ProGateView<Content: View, LockedContent: View>: View {
    @EnvironmentObject private var storeManager: StoreManager
    let content: () -> Content
    let lockedContent: () -> LockedContent

    init(
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder lockedContent: @escaping () -> LockedContent
    ) {
        self.content = content
        self.lockedContent = lockedContent
    }

    var body: some View {
        if storeManager.allowsProFeatures {
            content()
        } else {
            lockedContent()
        }
    }
}
