import SwiftUI
#if os(iOS)
import UIKit
import WidgetKit
#elseif os(macOS)
import AppKit
#endif

extension VVTermApp {
    #if DEBUG
    private var usesSyncSettingsUITestHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-sync-settings-harness"
        )
    }

    private var usesTrustedHostsSettingsUITestHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-trusted-hosts-settings-harness"
        )
    }

    private var usesServerDuplicateUITestHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-server-duplicate-harness"
        )
    }
    #endif

    #if os(iOS) && DEBUG
    private var usesTerminalKeyboardUITestHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-terminal-keyboard-harness")
    }

    private var usesTerminalSplitKeyboardUITestHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-terminal-split-keyboard-harness"
        )
    }

    private var usesTerminalReconnectUITestHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-terminal-reconnect-harness")
    }

    private var usesTerminalScreenAwakeUITestHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-terminal-screen-awake-harness")
    }

    private var usesNoticePresentationUITestHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-notice-harness")
    }

    private var usesStatsStorageUITestHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-stats-storage-harness")
    }

    private var usesStatsCardsLayoutUITestHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-stats-cards-layout-harness")
    }

    private var usesTerminalZenModeUITestHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-terminal-zen-mode-harness")
    }
    #endif

    #if os(macOS)
    @ViewBuilder
    private var macOSRootContent: some View {
        #if DEBUG
        if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-custom-theme-duplicate") {
            CustomThemeDuplicateUITestHarness()
        } else if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-notification-settings") {
            TerminalNotificationSettingsUITestHarness()
        } else if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-terminal-events") {
            TerminalEventsUITestHarness(tabManager: tabManager)
        } else if usesSyncSettingsUITestHarness {
            SyncSettingsUITestHarness()
        } else if usesTrustedHostsSettingsUITestHarness {
            TrustedHostsSettingsUITestHarness()
        } else if usesServerDuplicateUITestHarness {
            ServerDuplicateUITestHarness(
                serverManager: serverManager,
                dependencies: serverFormDependencies,
                makeLocalDiscoveryManager: makeLocalDiscoveryManager
            )
        } else if Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-mac-terminal-recovery-harness"
        ) {
            MacTerminalRecoveryUITestHarness(
                simulatesSuccess: !Foundation.ProcessInfo.processInfo.arguments.contains(
                    "--vvterm-ui-test-mac-terminal-recovery-failure"
                )
            )
        } else {
            macOSAppContent
        }
        #else
        macOSAppContent
        #endif
    }

    private var macOSAppContent: some View {
        ContentView(
            serverManager: serverManager,
            serverWakeCoordinator: serverWakeCoordinator,
            engagementTracker: engagementTracker,
            tabManager: tabManager,
            fileTabs: remoteFileTabManager,
            fileBrowser: remoteFileBrowserStore,
            statsTabs: statsTabManager,
            statsDependencies: statsDependencies,
            terminalSecurityActions: terminalSecurityActions,
            serverFormDependencies: serverFormDependencies,
            workspaceSelectionStore: workspaceSelectionStore,
            voiceInputRuntimeStore: voiceInputRuntimeStore,
            makeLocalDiscoveryManager: makeLocalDiscoveryManager,
            onOpenSettings: { settingsWindowPresenter.show() }
        )
            .environmentObject(ghosttyApp)
            .environmentObject(terminalThemeManager)
            .environmentObject(terminalAccessoryPreferencesManager)
            .modifier(AppearanceModifier())
            .task(id: ghosttyRuntimeConfiguration) {
                ghosttyApp.applyConfiguration(ghosttyRuntimeConfiguration)
            }
            .sheet(isPresented: .init(
                get: { !hasSeenWelcome },
                set: { if !$0 { hasSeenWelcome = true } }
            )) {
                WelcomeView(hasSeenWelcome: $hasSeenWelcome)
                    .adaptiveSoftScrollEdges()
            }
    }
    #endif

    #if os(iOS)
    private var iOSHostedEnvironmentBag: iOSHostedEnvironment {
        iOSHostedEnvironment(
            appIconSettings: appIconSettings,
            ghosttyApp: ghosttyApp,
            terminalThemeManager: terminalThemeManager,
            terminalAccessoryPreferencesManager: terminalAccessoryPreferencesManager,
            screenAwakeCoordinator: screenAwakeCoordinator,
            terminalFloatingControlPreferencesStore: terminalFloatingControlPreferencesStore,
            terminalNotificationNavigation: terminalNotificationNavigation,
            appLockManager: appLockManager,
            serverManager: serverManager,
            storeManager: storeManager,
            terminalFontStore: terminalFontStore,
            viewTabConfigurationManager: viewTabConfigurationManager,
            syncSettingsCoordinator: syncSettingsCoordinator,
            sshKeySettingsCoordinator: sshKeySettingsCoordinator,
            knownHostSettingsCoordinator: knownHostSettingsCoordinator
        )
    }

    @ViewBuilder
    private var iOSRootContent: some View {
        #if DEBUG
        if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-stats-collection") {
            StatsCollectionUITestHarness()
        } else if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-composer") {
            TerminalComposerUITestHarness(keyboard: tabManager.keyboardCoordinator)
        } else if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-custom-theme-duplicate") {
            CustomThemeDuplicateUITestHarness()
        } else if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-notification-settings") {
            TerminalNotificationSettingsUITestHarness()
        } else if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-terminal-events") {
            TerminalEventsUITestHarness(tabManager: tabManager)
        } else if usesSyncSettingsUITestHarness {
            SyncSettingsUITestHarness()
        } else if usesTrustedHostsSettingsUITestHarness {
            TrustedHostsSettingsUITestHarness()
        } else if usesServerDuplicateUITestHarness {
            ServerDuplicateUITestHarness(
                serverManager: serverManager,
                dependencies: serverFormDependencies,
                makeLocalDiscoveryManager: makeLocalDiscoveryManager
            )
        } else if usesNoticePresentationUITestHarness {
            NoticePresentationUITestHarness()
                .modifier(AppearanceModifier())
        } else if usesStatsCardsLayoutUITestHarness {
            StatsCardsLayoutUITestHarness()
                .modifier(AppearanceModifier())
        } else if usesTerminalZenModeUITestHarness {
            TerminalZenModeUITestHarness(
                tabManager: tabManager,
                voiceInputRuntimeStore: voiceInputRuntimeStore
            )
                .modifier(AppearanceModifier())
        } else if usesStatsStorageUITestHarness {
            StatsStorageUITestHarness()
                .modifier(AppearanceModifier())
        } else if usesTerminalScreenAwakeUITestHarness {
            TerminalScreenAwakeUITestHarness()
                .modifier(AppearanceModifier())
        } else if usesTerminalReconnectUITestHarness {
            TerminalReconnectUITestHarness(
                tabManager: tabManager,
                serverManager: serverManager,
                serverWakeCoordinator: serverWakeCoordinator,
                fileBrowser: remoteFileBrowserStore,
                engagementTracker: engagementTracker,
                statsDependencies: statsDependencies,
                terminalSecurityActions: terminalSecurityActions,
                serverFormDependencies: serverFormDependencies,
                voiceModelManagers: voiceModelManagers,
                voiceInputRuntimeStore: voiceInputRuntimeStore,
                hostedEnvironment: iOSHostedEnvironmentBag,
                makeLocalDiscoveryManager: makeLocalDiscoveryManager
            )
                .modifier(AppearanceModifier())
        } else if usesTerminalSplitKeyboardUITestHarness {
            TerminalSplitKeyboardUITestHarness(tabManager: tabManager)
                .modifier(AppearanceModifier())
        } else if usesTerminalKeyboardUITestHarness {
            TerminalKeyboardUITestHarness(
                tabManager: tabManager,
                voiceInputRuntimeStore: voiceInputRuntimeStore
            )
                .modifier(AppearanceModifier())
        } else {
            iOSAppContent
        }
        #else
        iOSAppContent
        #endif
    }

    private var monitorsWidgets: Bool {
        scenePhase == .active && storeManager.isPro && !appLockManager.fullAppLockEnabled
    }

    private var iOSAppContent: some View {
        iOSContentView(
            serverManager: serverManager,
            serverWakeCoordinator: serverWakeCoordinator,
            engagementTracker: engagementTracker,
            tabManager: tabManager,
            fileTabs: remoteFileTabManager,
            fileBrowser: remoteFileBrowserStore,
            statsDependencies: statsDependencies,
            terminalSecurityActions: terminalSecurityActions,
            serverFormDependencies: serverFormDependencies,
            voiceModelManagers: voiceModelManagers,
            voiceInputRuntimeStore: voiceInputRuntimeStore,
            hostedEnvironment: iOSHostedEnvironmentBag,
            makeLocalDiscoveryManager: makeLocalDiscoveryManager
        )
            .modifier(AppearanceModifier())
            .task(id: ghosttyRuntimeConfiguration) {
                ghosttyApp.applyConfiguration(ghosttyRuntimeConfiguration)
            }
            .sheet(isPresented: .init(
                get: { !hasSeenWelcome },
                set: { if !$0 { hasSeenWelcome = true } }
            )) {
                WelcomeView(hasSeenWelcome: $hasSeenWelcome)
                    .adaptiveSoftScrollEdges()
            }
    }
    #endif

    @SceneBuilder
    var body: some Scene {
        WindowGroup("", id: "main") {
            let appLocale = AppLanguage(rawValue: appLanguage)?.locale ?? Locale.current
            let root = AppLockContainer {
                NoticeAppHost(networkMonitor: networkMonitor) {
                    Group {
                        #if os(iOS)
                        iOSRootContent
                        #else
                        macOSRootContent
                            .onAppear { appIconSettings.restoreDockIcon() }
                            .onChange(of: systemColorScheme) { _ in appIconSettings.restoreDockIcon() }
                        #endif
                    }
                    .onAppear {
                        AppLanguage.applySelection(appLanguage)
                    }
                    .onChange(of: appLanguage) { newValue in
                        AppLanguage.applySelection(newValue)
                    }
                }
            }
            #if os(iOS)
            iOSHostedEnvironmentBag.apply(to: root, locale: appLocale, privacyModeEnabled: privacyModeEnabled)
                .onChange(of: privacyModeEnabled) { widgetRefresh.sync.privacyMode = $0 }
                .onChange(of: scenePhase) { phase in
                    if phase == .background { statsRuntimeStore.stopForBackground() }
                }
                .task(id: monitorsWidgets) {
                    if monitorsWidgets { await widgetRefresh.monitor(using: statsRuntimeStore) }
                }
            #else
            root
                .environment(\.locale, appLocale)
                .environment(\.privacyModeEnabled, privacyModeEnabled)
                .environmentObject(terminalNotificationNavigation)
                .environmentObject(appLockManager)
                .environmentObject(serverManager)
                .environmentObject(storeManager)
                .environmentObject(terminalFontStore)
                .environmentObject(viewTabConfigurationManager)
                .environmentObject(syncSettingsCoordinator)
                .environmentObject(sshKeySettingsCoordinator)
                .environmentObject(knownHostSettingsCoordinator)
            #endif
        }
        #if os(iOS)
        .backgroundTask(.appRefresh(ServerWidgetData.taskID)) { [widgetRefresh, statsRuntimeStore] in
            await widgetRefresh.run(using: statsRuntimeStore)
        }
        #elseif os(macOS)
        .onChange(of: terminalNotificationNavigation.pending) { destination in
            guard destination != nil else { return }
            if !MainWindowChromeBridge.bringMainWindowForward(in: NSApp.orderedWindows + NSApp.windows) {
                openWindow(id: "main")
            }
            NSApp.activate(ignoringOtherApps: true)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 1100, height: 700)
        .commands {
            VVTermCommands(
                aboutWindowPresenter: aboutWindowPresenter,
                settingsWindowPresenter: settingsWindowPresenter
            )
        }
        #endif
    }
}

#if os(iOS)
enum VVTermLauncherWidgetRefresh {
    private static let renderingRevision = 1
    private static let renderingRevisionKey = "launcherWidgetRenderingRevision"

    static func refreshIfNeeded() {
        let defaults = UserDefaults.standard
        guard defaults.integer(forKey: renderingRevisionKey) < renderingRevision else { return }

        WidgetCenter.shared.reloadTimelines(ofKind: VVTermWidgetKind.launcher)
        defaults.set(renderingRevision, forKey: renderingRevisionKey)
    }
}
#endif
