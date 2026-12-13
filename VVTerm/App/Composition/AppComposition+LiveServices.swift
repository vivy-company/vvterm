import Foundation

extension AppComposition {
    static func makeRemoteSessions() -> RemoteSessionClient {
        let remoteTmux = RemoteTmuxManager()
        return RemoteSessionClient(
            registry: RemoteSessionBackendRegistry(backends: [
                HerdrRemoteSessionBackend(),
                TmuxRemoteSessionBackend(tmux: remoteTmux),
                ZellijRemoteSessionBackend(),
                ZmxRemoteSessionBackend()
            ], nativeBackends: [RexRemoteSessionBackend.metadata])
        )
    }

    static func makeVoiceServices(defaults: UserDefaults) -> (VoiceSettingsModelManagerOwner, VoiceInputRuntimeStore) {
        let voiceSettingsPersistence = UserDefaultsVoiceSettingsPersistence(defaults: defaults)
        let voiceSettingsStore = VoiceSettingsStore(persistence: voiceSettingsPersistence)
        let voiceModelManagers = VoiceSettingsModelManagerOwner(
            settingsStore: voiceSettingsStore,
            makeManager: { kind, selectedModelID in
                MLXModelManager(
                    kind: kind,
                    selectedModelID: selectedModelID,
                    storageRoot: MLXModelManager.modelsRoot,
                    sessionLifecycle: .live,
                    operations: .live
                )
            }
        )
        let voiceInputRuntimeStore = VoiceInputRuntimeStore(
            settingsStore: voiceSettingsStore,
            makeRuntime: VoiceInputRuntimeLiveComposition.makeFactory(
                settingsStore: voiceSettingsStore
            )
        )
        return (voiceModelManagers, voiceInputRuntimeStore)
    }

    static func makeWakeCoordinator(
        connectionOperations: SSHConnectionOperationService, serverManager: ServerManager,
        keychainManager: KeychainManager, makeID: @escaping @Sendable () -> UUID
    ) -> ServerWakeCoordinator {
        ServerWakeCoordinator(
            dependencies: ServerWakeDependencies(
                sender: BSDWakeOnLANPacketSender(
                    interfaceProvider: SystemWakeOnLANInterfaceProvider(),
                    datagramSender: BSDWakeOnLANDatagramSender()
                ),
                macAddressResolver: SSHServerWakeOnLANMACAddressResolver(
                    connectionOperations: connectionOperations
                ),
                mutations: serverManager,
                credentials: keychainManager,
                makeID: makeID
            )
        )
    }

    static func makeServerFormDependencies(
        defaults: UserDefaults, keychainManager: KeychainManager, knownHostsManager: KnownHostsManager,
        connectionOperations: SSHConnectionOperationService, remoteMosh: RemoteMoshManager,
        remoteSessions: RemoteSessionClient, now: @escaping @Sendable () -> Date, makeID: @escaping @Sendable () -> UUID
    ) -> ServerFormDependencies {
        ServerFormDependencies.live(
            credentials: keychainManager,
            hostKeys: knownHostsManager,
            connectionOperations: connectionOperations,
            remoteMosh: remoteMosh,
            remoteSessionBackends: remoteSessions.backendMetadata,
            defaultRemoteSessionEnabled: {
                defaults.object(forKey: TerminalRemoteSessionDefaults.enabledKey) == nil
                    ? true
                    : defaults.bool(forKey: TerminalRemoteSessionDefaults.enabledKey)
            },
            defaultRemoteSessionBackendIdentifier: {
                let stored = defaults.string(
                    forKey: TerminalRemoteSessionDefaults.backendIdentifierKey
                ).map(RemoteSessionBackendIdentifier.init(rawValue:))
                return remoteSessions.backendMetadata.contains { $0.identifier == stored }
                    ? stored ?? .tmux
                    : .tmux
            },
            defaultRemoteSessionStartupBehavior: {
                defaults.string(forKey: TerminalRemoteSessionDefaults.startupBehaviorKey)
                    .flatMap(RemoteSessionStartupBehavior.init(persistedRawValue:)) ?? .ask
            },
            now: now,
            makeID: makeID
        )
    }

    static func makeRuntimeConfiguration(defaults: UserDefaults, terminalFontStore: TerminalFontStore) -> Ghostty.RuntimeConfiguration {
        #if os(macOS)
        let terminalOptionAsAltMode = defaults.string(
            forKey: TerminalDefaults.optionAsAltModeKey
        ) ?? TerminalOptionAsAltMode.none.rawValue
        #else
        let terminalOptionAsAltMode = TerminalOptionAsAltMode.none.rawValue
        #endif
        let terminalContentPadding = TerminalDefaults.storedContentPadding(defaults: defaults)
        return Ghostty.RuntimeConfiguration(
            fontSelection: TerminalFontSelectionPolicy.resolve(
                primaryFamily: terminalFontStore.preference.primaryFamily,
                cjkFamily: terminalFontStore.preference.cjkFamily,
                catalog: terminalFontStore.catalog,
                allowsProFeatures: true
            ),
            fontSize: defaults.object(forKey: TerminalDefaults.fontSizeKey) as? Double
                ?? TerminalDefaults.defaultFontSize,
            contentPadding: terminalContentPadding,
            cursorStyleRawValue: defaults.string(forKey: TerminalDefaults.cursorStyleKey)
                ?? TerminalDefaults.defaultCursorStyle.rawValue,
            cursorBlink: defaults.object(forKey: TerminalDefaults.cursorBlinkKey) as? Bool
                ?? TerminalDefaults.defaultCursorBlink,
            optionAsAltModeRawValue: terminalOptionAsAltMode,
            remoteClipboardPolicyRawValue: defaults.string(
                forKey: TerminalRemoteClipboardPolicy.userDefaultsKey
            ) ?? TerminalRemoteClipboardPolicy.defaultValue.rawValue
        )
    }
}
