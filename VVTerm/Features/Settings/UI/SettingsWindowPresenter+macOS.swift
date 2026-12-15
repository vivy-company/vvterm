#if os(macOS)
import AppKit
import SwiftUI

@MainActor
protocol SettingsWindowHandling: AnyObject {
    var isVisible: Bool { get }
    func presentSettingsWindow()
}

extension NSWindow: SettingsWindowHandling {
    func presentSettingsWindow() {
        makeKeyAndOrderFront(nil)
    }
}

/// Owns the macOS settings window and reuses it while it remains visible.
@MainActor
final class SettingsWindowPresenter {
    typealias MakeWindow = @MainActor () -> any SettingsWindowHandling

    private let makeWindow: MakeWindow
    private var settingsWindow: (any SettingsWindowHandling)?

    init(
        appIconSettings: AppIconSettings,
        appLockManager: AppLockManager,
        serverManager: ServerManager,
        terminalFontStore: TerminalFontStore,
        terminalThemeManager: TerminalThemeManager,
        terminalAccessoryPreferencesManager: TerminalAccessoryPreferencesManager,
        viewTabConfigurationManager: ViewTabConfigurationManager,
        storeManager: StoreManager,
        statsPreferencesStore: PreferencesStore,
        syncSettingsCoordinator: SyncSettingsCoordinator,
        sshKeySettingsCoordinator: SSHKeySettingsCoordinator,
        knownHostSettingsCoordinator: KnownHostSettingsCoordinator,
        voiceModelManagers: VoiceSettingsModelManagerOwner,
        remoteSessionBackends: [RemoteSessionBackendMetadata],
        ghosttyApp: GhosttyRuntime
    ) {
        makeWindow = {
            let settingsView = LocalizedSettingsView(
                appLockManager: appLockManager,
                serverManager: serverManager,
                terminalFontStore: terminalFontStore,
                terminalThemeManager: terminalThemeManager,
                terminalAccessoryPreferencesManager: terminalAccessoryPreferencesManager,
                viewTabConfigurationManager: viewTabConfigurationManager,
                storeManager: storeManager,
                syncSettingsCoordinator: syncSettingsCoordinator,
                sshKeySettingsCoordinator: sshKeySettingsCoordinator,
                knownHostSettingsCoordinator: knownHostSettingsCoordinator,
                statsPreferencesStore: statsPreferencesStore,
                voiceModelManagers: voiceModelManagers,
                remoteSessionBackends: remoteSessionBackends
            )
            return Self.makeSettingsWindow(
                rootView: settingsView.environmentObject(ghosttyApp).environmentObject(appIconSettings)
            )
        }
    }

    init(makeWindow: @escaping MakeWindow) {
        self.makeWindow = makeWindow
    }

    func show() {
        if let settingsWindow, settingsWindow.isVisible {
            settingsWindow.presentSettingsWindow()
            return
        }

        let window = makeWindow()
        window.presentSettingsWindow()
        settingsWindow = window
    }

    static func makeSettingsWindow<Content: View>(
        rootView: Content
    ) -> NSWindow {
        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "Settings"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false

        let toolbar = NSToolbar(identifier: "SettingsToolbar")
        toolbar.displayMode = .iconOnly
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        window.setContentSize(NSSize(width: 800, height: 600))
        window.minSize = NSSize(width: 750, height: 500)
        window.center()
        return window
    }
}

/// Observes language changes and injects the app-owned settings dependencies.
private struct LocalizedSettingsView: View {
    @AppStorage("appLanguage") private var appLanguage = AppLanguage.system.rawValue
    @State private var applicationPhase: ScenePhase = NSApplication.shared.isActive ? .active : .inactive
    @ObservedObject var appLockManager: AppLockManager
    @ObservedObject var serverManager: ServerManager
    @ObservedObject var terminalFontStore: TerminalFontStore
    @ObservedObject var terminalThemeManager: TerminalThemeManager
    @ObservedObject var terminalAccessoryPreferencesManager: TerminalAccessoryPreferencesManager
    @ObservedObject var viewTabConfigurationManager: ViewTabConfigurationManager
    @ObservedObject var storeManager: StoreManager
    @ObservedObject var syncSettingsCoordinator: SyncSettingsCoordinator
    @ObservedObject var sshKeySettingsCoordinator: SSHKeySettingsCoordinator
    @ObservedObject var knownHostSettingsCoordinator: KnownHostSettingsCoordinator
    let statsPreferencesStore: PreferencesStore
    let voiceModelManagers: VoiceSettingsModelManagerOwner
    let remoteSessionBackends: [RemoteSessionBackendMetadata]

    var body: some View {
        let locale = AppLanguage(rawValue: appLanguage)?.locale ?? Locale.current
        AppLockContainer {
            SettingsView(
                statsPreferencesStore: statsPreferencesStore,
                voiceModelManagers: voiceModelManagers,
                remoteSessionBackends: remoteSessionBackends
            )
                .modifier(AppearanceModifier())
                .adaptiveSoftScrollEdges()
                .environment(\.locale, locale)
                .environmentObject(terminalThemeManager)
                .environmentObject(terminalAccessoryPreferencesManager)
                .environmentObject(viewTabConfigurationManager)
                .environmentObject(serverManager)
                .environmentObject(storeManager)
                .environmentObject(terminalFontStore)
                .environmentObject(syncSettingsCoordinator)
                .environmentObject(sshKeySettingsCoordinator)
                .environmentObject(knownHostSettingsCoordinator)
        }
        .environment(\.scenePhase, applicationPhase)
        .environmentObject(appLockManager)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            applicationPhase = .active
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            applicationPhase = .inactive
        }
    }
}
#endif
