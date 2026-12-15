#if os(iOS)
import SwiftUI

/// Plain non-observable bag of app-level environment objects bridged into
/// UIKit-hosted SwiftUI columns without overwriting UIKit's live traits.
struct iOSHostedEnvironment {
    let appIconSettings: AppIconSettings
    let ghosttyApp: GhosttyRuntime
    let terminalThemeManager: TerminalThemeManager
    let terminalAccessoryPreferencesManager: TerminalAccessoryPreferencesManager
    let screenAwakeCoordinator: TerminalScreenAwakeCoordinator
    let terminalFloatingControlPreferencesStore: TerminalFloatingControlPreferencesStore
    let terminalNotificationNavigation: TerminalNotificationNavigationStore
    let appLockManager: AppLockManager
    let serverManager: ServerManager
    let storeManager: StoreManager
    let terminalFontStore: TerminalFontStore
    let viewTabConfigurationManager: ViewTabConfigurationManager
    let syncSettingsCoordinator: SyncSettingsCoordinator
    let sshKeySettingsCoordinator: SSHKeySettingsCoordinator
    let knownHostSettingsCoordinator: KnownHostSettingsCoordinator

    func apply<Content: View>(
        to content: Content,
        locale: Locale,
        privacyModeEnabled: Bool
    ) -> some View {
        content
            .environmentObject(appIconSettings)
            .environmentObject(ghosttyApp)
            .environmentObject(terminalThemeManager)
            .environmentObject(terminalAccessoryPreferencesManager)
            .environmentObject(screenAwakeCoordinator)
            .environmentObject(terminalFloatingControlPreferencesStore)
            .environmentObject(terminalNotificationNavigation)
            .environmentObject(appLockManager)
            .environmentObject(serverManager)
            .environmentObject(storeManager)
            .environmentObject(terminalFontStore)
            .environmentObject(viewTabConfigurationManager)
            .environmentObject(syncSettingsCoordinator)
            .environmentObject(sshKeySettingsCoordinator)
            .environmentObject(knownHostSettingsCoordinator)
            .environment(\.locale, locale)
            .environment(\.privacyModeEnabled, privacyModeEnabled)
            .adaptiveSoftScrollEdges()
    }
}
#endif
