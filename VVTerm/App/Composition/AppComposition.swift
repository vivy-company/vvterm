import Foundation
import UserNotifications

/// The single production dependency graph for the application.
@MainActor
struct AppComposition {
    let appIconSettings = AppIconSettings.live()
    let networkMonitor: NetworkMonitor
    let ghosttyApp: GhosttyRuntime
    let terminalNotificationNavigation: TerminalNotificationNavigationStore
    let storeManager: StoreManager
    let appLockManager: AppLockManager
    let serverManager: ServerManager
    let serverWakeCoordinator: ServerWakeCoordinator
    let engagementTracker: EngagementTracker
    let tabManager: TerminalTabManager
    let remoteFileTabManager: RemoteFileTabManager
    #if os(macOS)
    let statsTabManager: StatsTabManager
    #endif
    let remoteFileBrowserStore: RemoteFileBrowserStore
    let terminalFontStore: TerminalFontStore
    let terminalThemeManager: TerminalThemeManager
    let terminalAccessoryPreferencesManager: TerminalAccessoryPreferencesManager
    #if os(iOS)
    let widgetRefresh: ServerWidgetRefresh
    let terminalFloatingControlPreferencesStore: TerminalFloatingControlPreferencesStore
    #endif
    let statsPreferencesStore: PreferencesStore
    let serverVolumeVisibilityStore: ServerVolumeVisibilityStore
    #if os(macOS)
    let workspaceSelectionStore: WorkspaceSelectionStore
    #endif
    let voiceInputRuntimeStore: VoiceInputRuntimeStore
    let viewTabConfigurationManager: ViewTabConfigurationManager
    let cloudDataSyncCoordinator: AppCloudDataSyncCoordinator
    let syncSettingsCoordinator: SyncSettingsCoordinator
    let sshKeySettingsCoordinator: SSHKeySettingsCoordinator
    let knownHostSettingsCoordinator: KnownHostSettingsCoordinator
    let statsRuntimeStore: ServerStatsRuntimeStore
    let makeLocalDiscoveryManager: LocalSSHDiscoveryManagerFactory
    let serverFormDependencies: ServerFormDependencies
    let voiceModelManagers: VoiceSettingsModelManagerOwner
    let statsSecurityApprovalActions: ServerStatsSecurityApprovalActions
    let terminalSecurityActions: TerminalSecurityActions
    let appLifecycleDependencies: AppLifecycleDependencies
    #if os(macOS)
    let aboutWindowPresenter: AboutWindowPresenter
    let settingsWindowPresenter: SettingsWindowPresenter
    #endif

    static func live() -> Self { Self() }

    private init() {
        let defaults = UserDefaults.standard
        TerminalDefaults.applyIfNeeded(defaults: defaults)
        let notificationCenter = NotificationCenter.default
        let calendar = Calendar.current
        let now: @Sendable () -> Date = Date.init
        let makeID: @Sendable () -> UUID = UUID.init
        let defaultWorkspaceName: () -> String = {
            AppLanguage.localizedString(
                "My Servers",
                rawValue: defaults.string(forKey: AppLanguage.storageKey)
            )
        }
        let networkMonitor = NetworkMonitor.shared
        let cloudKitManager = CloudKitManager.shared
        let keychainManager = KeychainManager.shared
        let knownHostsManager = KnownHostsManager.shared
        let liveActivityManager = LiveActivityManager.shared
        let remoteMosh = RemoteMoshManager.shared
        let sshClientFactory = SSHClientLiveComposition.makeFactory(
            defaults: defaults,
            knownHostsManager: knownHostsManager,
            remoteMoshManager: remoteMosh,
            warnClassical: { host in
                NotificationCenter.default.post(name: .classicalSSHKeyExchange, object: host)
            }
        )
        let connectionOperations = SSHConnectionOperationService(
            clientFactory: sshClientFactory
        )
        let remoteSessions = Self.makeRemoteSessions()
        let eternalTerminalResumeStore = EternalTerminalResumeStore.shared
        let moshResumeStore = MoshResumeStore.shared
        let terminalSurfaceStore = GhosttyTerminalSurfaceStore()
        let deviceID = DeviceIdentity.id
        let platform = AppPlatformComposition.live(
            cloudKitManager: cloudKitManager,
            networkMonitor: networkMonitor,
            liveActivityManager: liveActivityManager
        )
        let applicationIsActive = platform.applicationIsActive
        let appLockManager = AppLockManager()
        let syncLifecycle = CloudKitSyncLifecycleDriver(
            defaults: defaults,
            notificationCenter: notificationCenter,
            now: now
        )
        let isSyncEnabled = { SyncSettings.isEnabled(in: defaults) }
        let terminalFontRepository = LocalTerminalFontRepository.applicationSupport(
            defaults: defaults
        )
        let cloudKitSync = CloudKitSyncLiveComposition.makeLive(
            transport: cloudKitManager,
            terminalFontRepository: terminalFontRepository,
            defaults: defaults,
            now: now,
            makeID: makeID
        )
        let cloudKitSyncCoordinator = cloudKitSync.coordinator
        self.makeLocalDiscoveryManager = {
            LocalSSHDiscoveryManager(
                dependencies: .live(
                    networkConnectionType: { networkMonitor.connectionType },
                    makeScanID: makeID
                )
            )
        }
        let serverDeletionCleanup = ServerDeletionCleanupRelay()
        let serverManager = ServerManager(
            dependencies: .live(
                defaults: defaults,
                serverCloud: cloudKitSync.serverCloud,
                credentialRepository: keychainManager,
                knownHosts: knownHostsManager,
                actionAuthorizer: appLockManager,
                syncRepository: cloudKitSyncCoordinator,
                didDeleteServerLocalData: { serverID in
                    serverDeletionCleanup.handleServerDeletion(serverID)
                },
                defaultWorkspaceName: defaultWorkspaceName,
                now: now,
                makeID: makeID
            )
        )
        let serverWakeCoordinator = Self.makeWakeCoordinator(
            connectionOperations: connectionOperations, serverManager: serverManager,
            keychainManager: keychainManager, makeID: makeID
        )
        self.serverFormDependencies = Self.makeServerFormDependencies(
            defaults: defaults, keychainManager: keychainManager, knownHostsManager: knownHostsManager,
            connectionOperations: connectionOperations, remoteMosh: remoteMosh,
            remoteSessions: remoteSessions, now: now, makeID: makeID
        )
        let engagementTracker = EngagementTracker(
            dependencies: .live(
                defaults: defaults,
                now: now,
                calendar: calendar,
                applicationIsActive: applicationIsActive
            )
        )
        let terminalFontStore = TerminalFontStore(
            dependencies: .live(
                repository: terminalFontRepository,
                cloud: cloudKitSync.terminalFontCloud,
                mutationQueue: cloudKitSyncCoordinator,
                syncLifecycle: syncLifecycle,
                isSyncEnabled: isSyncEnabled,
                now: now
            )
        )
        let terminalThemeManager = TerminalThemeManager(
            dependencies: .live(
                defaults: defaults,
                notificationCenter: notificationCenter,
                cloud: cloudKitSync.terminalThemeCloud,
                mutationQueue: cloudKitSyncCoordinator,
                syncLifecycle: syncLifecycle,
                themeFiles: TerminalThemeFileStore.appStorage,
                builtInThemeCatalog: BundleTerminalThemeCatalog(),
                paletteResolver: ThemeColorParserPaletteResolver(),
                isSyncEnabled: isSyncEnabled,
                now: now
            )
        )
        let storeManager = StoreManager(
            client: AppStoreKitClient(),
            effects: .live(engagementTracker: engagementTracker)
        )
        let fileTabs = RemoteFileTabManager(defaults: defaults)
        #if os(macOS)
        let statsTabs = StatsTabManager(defaults: defaults)
        self.statsTabManager = statsTabs
        #else
        let statsTabs: StatsTabManager? = nil
        #endif
        self.remoteFileTabManager = fileTabs
        let tabManager = TerminalTabManagerLiveComposition.makeManager(
            defaults: defaults,
            sshClientFactory: sshClientFactory,
            networkMonitor: networkMonitor,
            appLockManager: appLockManager,
            serverManager: serverManager,
            validateTabAccess: { server, state in
                if serverManager.isServerLocked(server, hasProAccess: storeManager.allowsProFeatures) {
                    throw VVTermError.serverLocked(server.name)
                }
                try SessionListActions.validateAccess(
                    to: server.id, view: .terminal, state: state, files: fileTabs, stats: statsTabs,
                    available: Set(serverManager.servers.map(\.id)), hasProAccess: storeManager.allowsProFeatures
                )
            },
            prepareInitialConnection: { server in
                serverWakeCoordinator.startAutomaticallyIfEnabled(for: server)
            },
            engagementTracker: engagementTracker,
            liveActivityManager: liveActivityManager,
            remoteMosh: remoteMosh,
            remoteSessions: remoteSessions,
            eternalTerminalResumeStore: eternalTerminalResumeStore,
            moshResumeStore: moshResumeStore,
            terminalSurfaceStore: terminalSurfaceStore,
            deviceID: deviceID,
            themeStyle: {
                TerminalRemoteSessionLiveComposition.themeStyle(
                    for: terminalThemeManager.themeSelection.darkThemeName
                )
            },
            applicationIsActive: applicationIsActive
        )
        let terminalAccessoryPreferencesManager = TerminalAccessoryPreferencesManager(
            dependencies: .live(
                defaults: defaults,
                cloud: cloudKitSync.terminalAccessoryCloud,
                mutationQueue: cloudKitSyncCoordinator,
                syncLifecycle: syncLifecycle,
                resolutionSource: cloudKitSync.terminalAccessoryResolutions,
                writerID: deviceID,
                isSyncEnabled: isSyncEnabled,
                now: now,
                makeID: makeID
            )
        )
        #if os(iOS)
        self.terminalFloatingControlPreferencesStore = TerminalFloatingControlPreferencesStore(
            repository: UserDefaultsTerminalFloatingControlPreferencesRepository(
                defaults: defaults
            )
        )
        #endif
        let statsPreferencesStore = PreferencesStore(
            dependencies: .live(
                defaults: defaults,
                cloud: cloudKitSync.statsPreferencesCloud,
                mutationQueue: cloudKitSyncCoordinator,
                syncLifecycle: syncLifecycle,
                resolutionSource: cloudKitSync.statsPreferencesResolutions,
                writerID: deviceID,
                isSyncEnabled: isSyncEnabled,
                now: now
            )
        )
        self.serverVolumeVisibilityStore = ServerVolumeVisibilityStore.live
        #if os(macOS)
        self.workspaceSelectionStore = WorkspaceSelectionLiveComposition.makeStore(
            defaults: defaults
        )
        #endif
        let viewTabConfigurationManager = ViewTabConfigurationManager(defaults: defaults)
        let (voiceModelManagers, voiceInputRuntimeStore) = Self.makeVoiceServices(defaults: defaults)
        #if os(iOS)
        widgetRefresh = ServerWidgetRefresh(
            servers: serverManager, lock: appLockManager, store: storeManager, defaults: defaults,
            probe: WidgetStatsProbe(keychain: keychainManager, hosts: knownHostsManager,
                                    factory: sshClientFactory, connections: connectionOperations)
        )
        let onSample = widgetRefresh.sync.publish
        #else
        let onSample: @MainActor (ServerStats, UUID) -> Void = { _, _ in }
        #endif
        let makeStatsCollector = Self.makeStatsCollectorFactory(
            keychainManager: keychainManager,
            knownHostsManager: knownHostsManager,
            connectionOperations: connectionOperations,
            sshClientFactory: sshClientFactory, onSample: onSample
        )
        let statsRuntimeStore = ServerStatsRuntimeStore(makeCollector: makeStatsCollector)
        self.terminalSecurityActions = Self.makeTerminalSecurityActions(
            keychainManager: keychainManager,
            knownHostsManager: knownHostsManager
        )
        let cloudDataSyncCoordinator = AppCloudDataSyncCoordinator(
            isEnabled: { SyncSettings.isEnabled(in: defaults) },
            steps: [
                { await cloudKitSyncCoordinator.drainPendingMutations() },
                {
                    await serverManager.refreshCloudData()
                    guard serverManager.stateStore.ambiguousCloudRecovery == nil,
                          serverManager.stateStore.error == nil else {
                        throw AppCloudDataSyncError.serverData
                    }
                },
                { try await terminalThemeManager.refreshFromCloud() },
                { try await terminalFontStore.refreshFromCloud() },
                { try await terminalAccessoryPreferencesManager.refreshFromCloud() },
                { try await statsPreferencesStore.refreshFromCloud() },
                { await cloudKitSyncCoordinator.drainPendingMutations() }
            ]
        )
        let syncSettingsCoordinator = SyncSettingsLiveComposition.makeCoordinator(
            refreshCloudData: cloudDataSyncCoordinator.refresh,
            cancelCloudDataRefresh: cloudDataSyncCoordinator.cancel,
            cloudKit: cloudKitManager,
            keychain: keychainManager,
            serverManager: serverManager,
            terminalTheme: terminalThemeManager,
            terminalFont: terminalFontStore,
            pendingSync: cloudKitSyncCoordinator,
            defaults: defaults
        )
        let sshKeySettingsCoordinator = SSHKeySettingsLiveComposition.makeCoordinator(
            keychain: keychainManager
        )
        let knownHostSettingsCoordinator = KnownHostSettingsLiveComposition.makeCoordinator(
            knownHosts: knownHostsManager
        )
        self.appLifecycleDependencies = platform.lifecycleDependencies
        let ghosttyRuntimeConfiguration = Self.makeRuntimeConfiguration(defaults: defaults, terminalFontStore: terminalFontStore)
        let terminalNotificationNavigation = TerminalNotificationNavigationStore(
            tabManager: tabManager,
            serverProvider: { id in serverManager.servers.first { $0.id == id } },
            unlockServer: { server in await appLockManager.ensureServerUnlocked(server) }
        )
        let ghosttyApp = GhosttyRuntime(
            configuration: ghosttyRuntimeConfiguration,
            notificationClient: NativeTerminalNotificationClient(
                center: .current(), defaults: defaults, onOpen: terminalNotificationNavigation.request
            ),
            autoStart: false
        )
        self.statsSecurityApprovalActions = Self.makeStatsSecurityApprovalActions(
            knownHostsManager: knownHostsManager
        )
        let remoteFileBrowserStore = Self.makeRemoteFileBrowserStore(
            tabManager: tabManager,
            serverManager: serverManager,
            credentialRepository: keychainManager,
            connectionOperations: connectionOperations,
            clientFactory: sshClientFactory,
            securityApprovalActions: Self.makeRemoteFileSecurityApprovalActions(
                knownHostsManager: knownHostsManager
            ),
            defaults: defaults
        )
        serverDeletionCleanup.bind(to: SessionListActions(
            tabManager: tabManager, fileTabs: fileTabs, fileBrowser: remoteFileBrowserStore,
            statsTabs: statsTabs, statsRuntimeStore: statsRuntimeStore
        ))
        #if os(macOS)
        self.aboutWindowPresenter = AboutWindowPresenter(appIconSettings: appIconSettings)
        let settingsWindowPresenter = SettingsWindowPresenter(
            appIconSettings: appIconSettings,
            appLockManager: appLockManager,
            serverManager: serverManager,
            terminalFontStore: terminalFontStore,
            terminalThemeManager: terminalThemeManager,
            terminalAccessoryPreferencesManager: terminalAccessoryPreferencesManager,
            viewTabConfigurationManager: viewTabConfigurationManager,
            storeManager: storeManager,
            statsPreferencesStore: statsPreferencesStore,
            syncSettingsCoordinator: syncSettingsCoordinator,
            sshKeySettingsCoordinator: sshKeySettingsCoordinator,
            knownHostSettingsCoordinator: knownHostSettingsCoordinator,
            voiceModelManagers: voiceModelManagers,
            remoteSessionBackends: remoteSessions.backendMetadata,
            ghosttyApp: ghosttyApp
        )
        #endif

        self.networkMonitor = networkMonitor
        self.ghosttyApp = ghosttyApp
        self.terminalNotificationNavigation = terminalNotificationNavigation
        self.storeManager = storeManager
        self.appLockManager = appLockManager
        self.serverManager = serverManager
        self.serverWakeCoordinator = serverWakeCoordinator
        self.engagementTracker = engagementTracker
        self.tabManager = tabManager
        self.remoteFileBrowserStore = remoteFileBrowserStore
        self.terminalFontStore = terminalFontStore
        self.terminalThemeManager = terminalThemeManager
        self.terminalAccessoryPreferencesManager = terminalAccessoryPreferencesManager
        self.statsPreferencesStore = statsPreferencesStore
        self.voiceInputRuntimeStore = voiceInputRuntimeStore
        self.viewTabConfigurationManager = viewTabConfigurationManager
        self.cloudDataSyncCoordinator = cloudDataSyncCoordinator
        self.syncSettingsCoordinator = syncSettingsCoordinator
        self.sshKeySettingsCoordinator = sshKeySettingsCoordinator
        self.knownHostSettingsCoordinator = knownHostSettingsCoordinator
        self.statsRuntimeStore = statsRuntimeStore
        self.voiceModelManagers = voiceModelManagers
        #if os(macOS)
        self.settingsWindowPresenter = settingsWindowPresenter
        #endif
    }
}
