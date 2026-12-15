//
//  VVTermApp.swift
//  VVTerm
//

import SwiftUI
#if os(iOS)
import UIKit
import WidgetKit
#elseif os(macOS)
import AppKit
#endif

@main
enum VVTermEntryPoint {
    @MainActor
    static func main() {
        #if DEBUG
        // Hosted unit tests have no CloudKit entitlement on the CI runner.
        let environment = Foundation.ProcessInfo.processInfo.environment
        if environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil {
            UnitTestHost.main()
            return
        }
        #endif
        VVTermApp.main()
    }

    #if DEBUG
    private struct UnitTestHost: App {
        var body: some Scene {
            WindowGroup { EmptyView() }
        }
    }
    #endif
}

struct VVTermApp: App {
    init() {
        let composition = AppComposition.live()
        appIconSettings = composition.appIconSettings
        networkMonitor = composition.networkMonitor
        tabManager = composition.tabManager
        voiceInputRuntimeStore = composition.voiceInputRuntimeStore
        statsRuntimeStore = composition.statsRuntimeStore
        makeLocalDiscoveryManager = composition.makeLocalDiscoveryManager
        serverFormDependencies = composition.serverFormDependencies
        voiceModelManagers = composition.voiceModelManagers
        statsSecurityApprovalActions = composition.statsSecurityApprovalActions
        terminalSecurityActions = composition.terminalSecurityActions
        _ghosttyApp = StateObject(wrappedValue: composition.ghosttyApp)
        _terminalNotificationNavigation = StateObject(wrappedValue: composition.terminalNotificationNavigation)
        _storeManager = StateObject(wrappedValue: composition.storeManager)
        _appLockManager = StateObject(wrappedValue: composition.appLockManager)
        _serverManager = StateObject(wrappedValue: composition.serverManager)
        _serverWakeCoordinator = StateObject(
            wrappedValue: composition.serverWakeCoordinator
        )
        _engagementTracker = StateObject(wrappedValue: composition.engagementTracker)
        _remoteFileTabManager = StateObject(wrappedValue: composition.remoteFileTabManager)
        #if os(macOS)
        _statsTabManager = StateObject(wrappedValue: composition.statsTabManager)
        #endif
        _remoteFileBrowserStore = StateObject(wrappedValue: composition.remoteFileBrowserStore)
        _terminalFontStore = StateObject(
            wrappedValue: composition.terminalFontStore
        )
        _terminalThemeManager = StateObject(wrappedValue: composition.terminalThemeManager)
        _terminalAccessoryPreferencesManager = StateObject(
            wrappedValue: composition.terminalAccessoryPreferencesManager
        )
        #if os(iOS)
        widgetRefresh = composition.widgetRefresh
        _terminalFloatingControlPreferencesStore = StateObject(
            wrappedValue: composition.terminalFloatingControlPreferencesStore
        )
        #endif
        _statsPreferencesStore = StateObject(wrappedValue: composition.statsPreferencesStore)
        _serverVolumeVisibilityStore = StateObject(
            wrappedValue: composition.serverVolumeVisibilityStore
        )
        _viewTabConfigurationManager = StateObject(
            wrappedValue: composition.viewTabConfigurationManager
        )
        _syncSettingsCoordinator = StateObject(wrappedValue: composition.syncSettingsCoordinator)
        _sshKeySettingsCoordinator = StateObject(
            wrappedValue: composition.sshKeySettingsCoordinator
        )
        _knownHostSettingsCoordinator = StateObject(
            wrappedValue: composition.knownHostSettingsCoordinator
        )
        #if os(macOS)
        _workspaceSelectionStore = StateObject(wrappedValue: composition.workspaceSelectionStore)
        aboutWindowPresenter = composition.aboutWindowPresenter
        settingsWindowPresenter = composition.settingsWindowPresenter
        #endif

        appDelegate.configure(
            tabManager: composition.tabManager,
            cloudDataSync: composition.cloudDataSyncCoordinator,
            appLockManager: composition.appLockManager,
            lifecycleDependencies: composition.appLifecycleDependencies
        )
        composition.storeManager.start()

        #if os(iOS)
        VVTermLauncherWidgetRefresh.refreshIfNeeded()
        #endif
    }

    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    #else
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    #endif

    #if os(macOS)
    @Environment(\.colorScheme) var systemColorScheme
    @Environment(\.openWindow) var openWindow
    #endif
    @StateObject var ghosttyApp: GhosttyRuntime
    @StateObject var terminalNotificationNavigation: TerminalNotificationNavigationStore
    #if os(iOS)
    @Environment(\.scenePhase) var scenePhase
    let widgetRefresh: ServerWidgetRefresh
    @StateObject var screenAwakeCoordinator = TerminalScreenAwakeCoordinator()
    #endif
    @StateObject var appLockManager: AppLockManager
    @StateObject var serverManager: ServerManager
    @StateObject var serverWakeCoordinator: ServerWakeCoordinator
    @StateObject var engagementTracker: EngagementTracker
    let appIconSettings: AppIconSettings
    let networkMonitor: NetworkMonitor
    let tabManager: TerminalTabManager
    @StateObject var storeManager: StoreManager
    @StateObject var remoteFileTabManager: RemoteFileTabManager
    @StateObject var remoteFileBrowserStore: RemoteFileBrowserStore
    #if os(macOS)
    @StateObject var statsTabManager: StatsTabManager
    #endif
    @StateObject var terminalFontStore: TerminalFontStore
    @StateObject var terminalThemeManager: TerminalThemeManager
    @StateObject var terminalAccessoryPreferencesManager: TerminalAccessoryPreferencesManager
    #if os(iOS)
    @StateObject var terminalFloatingControlPreferencesStore:
        TerminalFloatingControlPreferencesStore
    #endif
    @StateObject private var statsPreferencesStore: PreferencesStore
    @StateObject private var serverVolumeVisibilityStore: ServerVolumeVisibilityStore
    #if os(macOS)
    @StateObject var workspaceSelectionStore: WorkspaceSelectionStore
    #endif
    let voiceInputRuntimeStore: VoiceInputRuntimeStore
    @StateObject var viewTabConfigurationManager: ViewTabConfigurationManager
    @StateObject var syncSettingsCoordinator: SyncSettingsCoordinator
    @StateObject var sshKeySettingsCoordinator: SSHKeySettingsCoordinator
    @StateObject var knownHostSettingsCoordinator: KnownHostSettingsCoordinator
    let statsRuntimeStore: ServerStatsRuntimeStore
    let makeLocalDiscoveryManager: LocalSSHDiscoveryManagerFactory
    let serverFormDependencies: ServerFormDependencies
    let voiceModelManagers: VoiceSettingsModelManagerOwner
    private let statsSecurityApprovalActions: ServerStatsSecurityApprovalActions
    let terminalSecurityActions: TerminalSecurityActions
    #if os(macOS)
    let aboutWindowPresenter: AboutWindowPresenter
    let settingsWindowPresenter: SettingsWindowPresenter
    #endif

    // Welcome screen flag
    @AppStorage("hasSeenWelcome") var hasSeenWelcome = false

    // App language
    @AppStorage("appLanguage") var appLanguage = AppLanguage.system.rawValue
    @AppStorage(PrivacyModeSettings.enabledKey) var privacyModeEnabled = false

    // Terminal settings to watch for changes
    @AppStorage(TerminalDefaults.fontSizeKey) private var terminalFontSize = TerminalDefaults.defaultFontSize
    @AppStorage(TerminalDefaults.contentPaddingHorizontalKey)
    private var terminalContentPaddingHorizontal = TerminalDefaults.defaultContentPadding
    @AppStorage(TerminalDefaults.contentPaddingVerticalKey)
    private var terminalContentPaddingVertical = TerminalDefaults.defaultContentPadding
    @AppStorage(TerminalDefaults.cursorStyleKey) private var terminalCursorStyle = TerminalDefaults.defaultCursorStyle.rawValue
    @AppStorage(TerminalDefaults.cursorBlinkKey) private var terminalCursorBlink = TerminalDefaults.defaultCursorBlink
    #if os(macOS)
    @AppStorage(TerminalDefaults.optionAsAltModeKey) private var terminalOptionAsAltMode = TerminalOptionAsAltMode.none.rawValue
    #endif
    @AppStorage(TerminalRemoteClipboardPolicy.userDefaultsKey)
    private var remoteClipboardPolicy = TerminalRemoteClipboardPolicy.defaultValue.rawValue

    private var terminalOptionAsAltModeRawValue: String {
        #if os(macOS)
        terminalOptionAsAltMode
        #else
        TerminalOptionAsAltMode.none.rawValue
        #endif
    }

    var ghosttyRuntimeConfiguration: Ghostty.RuntimeConfiguration {
        Ghostty.RuntimeConfiguration(
            fontSelection: TerminalFontSelectionPolicy.resolve(
                primaryFamily: terminalFontStore.preference.primaryFamily,
                cjkFamily: terminalFontStore.preference.cjkFamily,
                catalog: terminalFontStore.catalog,
                allowsProFeatures: storeManager.allowsProFeatures
            ),
            fontSize: terminalFontSize,
            contentPadding: TerminalContentPadding(
                horizontal: terminalContentPaddingHorizontal,
                vertical: terminalContentPaddingVertical
            ),
            cursorStyleRawValue: terminalCursorStyle,
            cursorBlink: terminalCursorBlink,
            optionAsAltModeRawValue: terminalOptionAsAltModeRawValue,
            remoteClipboardPolicyRawValue: remoteClipboardPolicy
        )
    }

    var statsDependencies: ServerStatsScreenDependencies {
        ServerStatsScreenDependencies(
            runtimeStore: statsRuntimeStore,
            preferencesStore: statsPreferencesStore,
            volumeVisibilityStore: serverVolumeVisibilityStore,
            securityApprovalActions: statsSecurityApprovalActions
        )
    }
}
