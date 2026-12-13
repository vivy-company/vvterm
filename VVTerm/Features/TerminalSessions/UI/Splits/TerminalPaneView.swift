import Foundation
import SwiftUI
import os.log
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Terminal Pane View

/// Renders a single terminal pane (leaf in split tree)
struct TerminalPaneView: View {
    let paneId: UUID
    let server: Server
    let tabManager: TerminalTabManager
    @StateObject private var panePresentation: TerminalPanePresentationProjection
    @ObservedObject var reconnectCoordinator: TerminalReconnectCoordinator
    @ObservedObject var remoteSessionCoordinator: TerminalRemoteSessionCoordinator
    let securityActions: TerminalSecurityActions
    let isFocused: Bool
    let isTabSelected: Bool
    let onFocus: () -> Void
    let onProcessExit: () -> Void
    let terminalContextMenuActions: TerminalContextMenuActions
    let onPaneKeyboardShortcut: (TerminalSplitCommand) -> Void
    let appearance: TerminalAppearanceSnapshot
    let showsVoiceButton: Bool
    let onVoiceTrigger: (TerminalVoicePresentationState.RecordingStyle) -> Void
    let composerVoice: TerminalComposerVoiceInput?
    #if os(macOS)
    let macChromePosition: MacTerminalPaneChromePosition
    let macFallbackTitle: String
    let macIsSplitZoomed: Bool
    let macCanSplitRight: Bool
    let macCanSplitDown: Bool
    let macCanToggleZoom: Bool
    let macCanClosePane: Bool
    let macChromeActions: MacTerminalPaneChromeActions?
    #endif

    @EnvironmentObject var ghosttyApp: GhosttyRuntime
    @EnvironmentObject private var appLockManager: AppLockManager
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.openURL) var openURL

    @StateObject var linkCoordinator = TerminalLinkCoordinator()
    @State var isReady = false
    @State var credentials: ServerCredentials?
    @State var credentialLoadErrorMessage: String?
    @State var showingRemoteSessionSetupPrompt = false
    @State var moshServerMaintenancePrompt: MoshServerMaintenanceAction?
    @State var isInstallingMosh = false
    @State var operationNotice: NoticeItem?
    @State var dismissFallbackBanner = false
    @StateObject var connectWatchdog = TerminalConnectionWatchdog()
    @State var securityApprovalRequest: ServerSecurityApprovalRequest?
    @ObservedObject var richPasteUI: TerminalRichPasteUIModel

    @AppStorage(TerminalDefaults.sshAutoReconnectKey) var autoReconnectEnabled = true

    #if os(macOS)
    init(
        paneId: UUID,
        server: Server,
        tabManager: TerminalTabManager,
        securityActions: TerminalSecurityActions,
        isFocused: Bool,
        isTabSelected: Bool,
        onFocus: @escaping () -> Void,
        onProcessExit: @escaping () -> Void,
        terminalContextMenuActions: TerminalContextMenuActions,
        onPaneKeyboardShortcut: @escaping (TerminalSplitCommand) -> Void,
        appearance: TerminalAppearanceSnapshot,
        showsVoiceButton: Bool,
        onVoiceTrigger: @escaping (TerminalVoicePresentationState.RecordingStyle) -> Void,
        composerVoice: TerminalComposerVoiceInput? = nil,
        macChromePosition: MacTerminalPaneChromePosition = .root(hasSplits: false),
        macFallbackTitle: String = "",
        macIsSplitZoomed: Bool = false,
        macCanSplitRight: Bool = false,
        macCanSplitDown: Bool = false,
        macCanToggleZoom: Bool = false,
        macCanClosePane: Bool = false,
        macChromeActions: MacTerminalPaneChromeActions? = nil
    ) {
        self.paneId = paneId
        self.server = server
        self.tabManager = tabManager
        _panePresentation = StateObject(
            wrappedValue: TerminalPanePresentationProjection(
                paneId: paneId,
                sessionState: tabManager.sessionState
            )
        )
        _reconnectCoordinator = ObservedObject(wrappedValue: tabManager.reconnectCoordinator)
        _remoteSessionCoordinator = ObservedObject(wrappedValue: tabManager.remoteSessionCoordinator)
        self.securityActions = securityActions
        self.isFocused = isFocused
        self.isTabSelected = isTabSelected
        self.onFocus = onFocus
        self.onProcessExit = onProcessExit
        self.terminalContextMenuActions = terminalContextMenuActions
        self.onPaneKeyboardShortcut = onPaneKeyboardShortcut
        self.appearance = appearance
        self.showsVoiceButton = showsVoiceButton
        self.onVoiceTrigger = onVoiceTrigger
        self.composerVoice = composerVoice
        self.macChromePosition = macChromePosition
        self.macFallbackTitle = macFallbackTitle
        self.macIsSplitZoomed = macIsSplitZoomed
        self.macCanSplitRight = macCanSplitRight
        self.macCanSplitDown = macCanSplitDown
        self.macCanToggleZoom = macCanToggleZoom
        self.macCanClosePane = macCanClosePane
        self.macChromeActions = macChromeActions
        _richPasteUI = ObservedObject(
            wrappedValue: tabManager.richPasteRuntimeStore.runtime(
                for: paneId,
                tabManager: tabManager
            ).uiModel
        )
    }
    #else
    init(
        paneId: UUID,
        server: Server,
        tabManager: TerminalTabManager,
        securityActions: TerminalSecurityActions,
        isFocused: Bool,
        isTabSelected: Bool,
        onFocus: @escaping () -> Void,
        onProcessExit: @escaping () -> Void,
        terminalContextMenuActions: TerminalContextMenuActions,
        onPaneKeyboardShortcut: @escaping (TerminalSplitCommand) -> Void,
        appearance: TerminalAppearanceSnapshot,
        showsVoiceButton: Bool,
        onVoiceTrigger: @escaping (TerminalVoicePresentationState.RecordingStyle) -> Void,
        composerVoice: TerminalComposerVoiceInput? = nil
    ) {
        self.paneId = paneId
        self.server = server
        self.tabManager = tabManager
        _panePresentation = StateObject(
            wrappedValue: TerminalPanePresentationProjection(
                paneId: paneId,
                sessionState: tabManager.sessionState
            )
        )
        _reconnectCoordinator = ObservedObject(wrappedValue: tabManager.reconnectCoordinator)
        _remoteSessionCoordinator = ObservedObject(wrappedValue: tabManager.remoteSessionCoordinator)
        self.securityActions = securityActions
        self.isFocused = isFocused
        self.isTabSelected = isTabSelected
        self.onFocus = onFocus
        self.onProcessExit = onProcessExit
        self.terminalContextMenuActions = terminalContextMenuActions
        self.onPaneKeyboardShortcut = onPaneKeyboardShortcut
        self.appearance = appearance
        self.showsVoiceButton = showsVoiceButton
        self.onVoiceTrigger = onVoiceTrigger
        self.composerVoice = composerVoice
        _richPasteUI = ObservedObject(
            wrappedValue: tabManager.richPasteRuntimeStore.runtime(
                for: paneId,
                tabManager: tabManager
            ).uiModel
        )
    }
    #endif

    var paneState: TerminalPanePresentationState? {
        panePresentation.state
    }

    var connectionState: ConnectionState {
        paneState?.connectionState ?? .idle
    }

    var reconnectInFlight: Bool {
        reconnectAttempt != nil
    }

    var reconnectAttempt: TerminalReconnectCoordinator.Attempt? {
        reconnectCoordinator.attempt(for: paneId)
    }

    var connectionGeneration: UUID {
        reconnectCoordinator.connectionGeneration(for: paneId)
    }

    var credentialBinding: ServerCredentialBinding {
        ServerCredentialBinding(server: server)
    }

    var showingSecurityApproval: Binding<Bool> {
        Binding(
            get: { securityApprovalRequest != nil },
            set: { isPresented in
                if !isPresented {
                    securityApprovalRequest = nil
                }
            }
        )
    }

    /// Should this pane actually have focus (both tab selected AND pane focused)
    var shouldFocus: Bool {
        isTabSelected && isFocused
    }

    /// Check if terminal already exists (reuse case)
    var terminalExists: Bool {
        tabManager.terminalSurfaceStore.surface(for: paneId) != nil
    }

    var fallbackBannerMessage: String? {
        guard paneState?.activeTransport == .sshFallback else { return nil }
        guard !dismissFallbackBanner else { return nil }
        return paneState?.moshFallbackReason?.bannerMessage ?? String(localized: "Using SSH fallback for this session.")
    }

    var offeredMoshServerMaintenance: MoshServerMaintenanceAction? {
        guard server.connectionMode == .mosh else { return nil }
        guard paneState?.activeTransport == .sshFallback else { return nil }
        return paneState?.transportState.moshServerMaintenanceAction
    }

    var showingMoshServerMaintenancePrompt: Binding<Bool> {
        Binding(
            get: { moshServerMaintenancePrompt != nil },
            set: { isPresented in
                if !isPresented {
                    moshServerMaintenancePrompt = nil
                }
            }
        )
    }

    var moshServerPromptTitle: String {
        switch moshServerMaintenancePrompt {
        case .repair:
            return String(localized: "Repair mosh-server?")
        case .install, .none:
            return String(localized: "Install mosh-server?")
        }
    }

    var moshServerPromptAction: String {
        switch moshServerMaintenancePrompt ?? offeredMoshServerMaintenance {
        case .repair:
            return String(localized: "Repair")
        case .install, .none:
            return String(localized: "Install")
        }
    }

    var moshServerPromptMessage: String {
        switch moshServerMaintenancePrompt {
        case .repair:
            return String(localized: "Mosh is selected, but the installed mosh-server cannot run. Repair its package installation and reconnect?")
        case .install, .none:
            return String(localized: "Mosh is selected for this server, but mosh-server is missing on the host.")
        }
    }

    var shouldShowMoshDurabilityHint: Bool {
        guard server.connectionMode == .mosh else { return false }
        return paneState?.remoteSessionStatus == .off
    }

    var shouldUseReconnectBannerPresentation: Bool {
        TerminalConnectionPresentationPolicy.usesReconnectBanner(
            connectionState: connectionState,
            hasEstablishedConnection: paneState?.hasEstablishedConnection == true,
            automaticReconnectAllowed: automaticReconnectAllowed,
            isReconnectPreparationInFlight: reconnectInFlight
        )
    }

    var automaticReconnectAllowed: Bool {
        guard autoReconnectEnabled else { return false }
        if case .failed = connectionState {
            return paneState?.disconnectReason?.allowsAutomaticReconnect == true
        }
        return paneState?.disconnectReason?.allowsAutomaticReconnect ?? true
    }

    var isAwaitingRemoteSessionSelection: Bool {
        remoteSessionCoordinator.attachPrompt?.paneId == paneId
    }

    var remoteSessionBackendMetadata: RemoteSessionBackendMetadata? {
        let identifier = remoteSessionCoordinator.backendIdentifier(for: server.id)
        return remoteSessionCoordinator.backendMetadata.first { $0.identifier == identifier }
    }

    private var remoteSessionBackendName: String {
        let identifier = remoteSessionCoordinator.backendIdentifier(for: server.id)
        return remoteSessionBackendMetadata?.displayName ?? identifier.rawValue
    }

    var remoteSessionSetupTitle: String {
        paneState?.remoteSessionStatus.setupPromptTitle(backendName: remoteSessionBackendName) ?? ""
    }

    var remoteSessionSetupMessage: String {
        paneState?.remoteSessionStatus.setupPromptMessage(backendName: remoteSessionBackendName) ?? ""
    }
}
