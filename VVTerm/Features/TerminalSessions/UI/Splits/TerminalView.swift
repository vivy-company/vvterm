//
//  TerminalView.swift
//  VVTerm
//
//  Renders a single tab's terminal content (with optional splits).
//  Each tab is isolated - splits happen within the tab, not across tabs.
//

import Foundation
import SwiftUI
import os.log
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

// MARK: - Terminal Tab View

/// Renders a single terminal tab with its split layout
struct TerminalTabView: View {
    let tab: TerminalTab
    let server: Server
    let tabManager: TerminalTabManager
    let securityActions: TerminalSecurityActions
    let isSelected: Bool
    let isSplitZoomed: Bool
    let appearance: TerminalAppearanceSnapshot
    @ObservedObject var voiceSettingsStore: VoiceSettingsStore
    @ObservedObject var audioService: AudioService
    @ObservedObject var voiceRecordingOperation: VoiceRecordingOperationCoordinator
    #if os(macOS)
    @ObservedObject var macPaneCloseAnimator: MacTerminalPaneCloseAnimator
    var macPaneChromeActions: MacTerminalPaneChromeActions? = nil
    #endif

    @State private var layoutVersion: Int = 0
    @State private var showingCloseConfirmation = false
    @State private var showingSplitPaneUpgradeAlert = false

    @EnvironmentObject var ghosttyApp: GhosttyRuntime
    @EnvironmentObject private var storeManager: StoreManager
    @Environment(\.scenePhase) private var scenePhase

    @State private var voiceDraftTarget: TerminalComposerStore?
    @State private var showingPermissionError = false
    @State private var permissionErrorMessage = ""
    #if os(macOS)
    @State private var keyMonitor: Any?
    #endif

    private var dividerColor: Color {
        guard let components = ThemeColorParser.splitDividerComponents(
            for: appearance.activeTheme.palette.backgroundHex
        ) else {
            return Color(white: 0.3)
        }
        return Color(
            .sRGB,
            red: components.red,
            green: components.green,
            blue: components.blue,
            opacity: components.alpha
        )
    }

    private var focusedTerminal: GhosttyTerminalView? {
        tabManager.terminalSurfaceStore.ghosttySurface(for: tab.focusedPaneId)
    }

    private var hasFocusedTerminal: Bool {
        focusedTerminal != nil
    }

    private var showingVoiceRecording: Bool { voiceRecordingOperation.isActive }
    private var voiceProcessing: Bool { voiceRecordingOperation.isProcessing }

    /// Split actions for menu commands - only active when this tab is selected
    private var splitActions: TerminalSplitActions? {
        guard isSelected else { return nil }
        return TerminalSplitActions(
            perform: handleSplitCommand,
            isEnabled: { tabManager.canPerformSplitCommand($0, in: tab) },
            isZoomed: { isSplitZoomed }
        )
    }

    @ViewBuilder
    private func withTerminalKeyboardAvoidance<Content: View>(_ content: Content) -> some View {
        #if os(iOS)
        // The iOS tab container owns the stationary keyboard viewport.
        content
        #else
        content.terminalKeyboardAvoidance(
            focusedPaneId: isSelected ? tab.focusedPaneId : nil,
            paneIds: tab.allPaneIds,
            terminalSurfaceChange: tabManager.terminalSurfaceStore.latestChange,
            terminalProvider: { tabManager.terminalSurfaceStore.ghosttySurface(for: $0) }
        )
        #endif
    }

    var body: some View {
        withTerminalKeyboardAvoidance(ZStack {
            // Refresh when terminals register/unregister so overlays can update immediately.
            let _ = tabManager.terminalSurfaceStore.latestChange
            #if os(macOS)
            MacTerminalSplitTileCanvas(
                layout: tab.layout,
                rootPaneId: tab.rootPaneId,
                focusedPaneId: tab.focusedPaneId,
                isSplitZoomed: isSplitZoomed,
                closingPaneId: macPaneCloseAnimator.closingPaneId(for: tab.id),
                onCloseFinished: { macPaneCloseAnimator.animationFinished(for: tab.id, paneId: $0) },
                dividerColor: dividerColor,
                onFocusPane: { focusPane($0) },
                onUpdateRatio: { node, ratio in
                    updateRatio(node: node, newRatio: ratio)
                },
                onEqualize: { equalizeLayout() }
            ) { paneId, position in
                macPaneView(paneId: paneId, position: position)
            }
            #else
            if isSplitZoomed, tab.hasSplits {
                renderPane(tab.focusedPaneId, hasSplits: false, isTopLeft: true, isTopEdge: true)
            } else if let layout = tab.layout {
                renderNode(layout, isTopLeft: true, isTopEdge: true)
            } else {
                renderPane(tab.rootPaneId, hasSplits: false, isTopLeft: true, isTopEdge: true)
            }
            #endif

            if shouldShowVoiceOverlay {
                platformVoiceOverlay
            }
        }
        .terminalCommandFocusValues(
            activeServerId: isSelected ? server.id : nil,
            activePaneId: isSelected ? tab.focusedPaneId : nil,
            splitActions: splitActions
        )
        )
        .terminalCloseConfirmationAlert(
            isPresented: $showingCloseConfirmation,
            message: String(localized: "The remote connection will be terminated."),
            onClose: closeCurrentPane
        )
        .alert("Voice Input Unavailable", isPresented: $showingPermissionError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(permissionErrorMessage)
        }
        .splitPaneProFeatureAlert(isPresented: $showingSplitPaneUpgradeAlert)
        .onAppear {
            updateKeyMonitor()
        }
        .onChange(of: voiceSettingsStore.settings.terminalVoiceButtonEnabled) { enabled in
            if !enabled { cancelVoiceRecording() }
        }
        .onChange(of: isSelected) { _ in
            updateKeyMonitor()
            if !isSelected {
                cancelVoiceRecording()
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                cancelVoiceRecording()
            }
        }
        .onChange(of: showingVoiceRecording) { isRecording in
            publishVoiceRecordingState(isRecording)
        }
        .onChange(of: tab.focusedPaneId) { _ in
            if voiceDraftTarget != nil { cancelVoiceRecording() }
            if showingVoiceRecording {
                publishVoiceRecordingState(true)
            }
        }
        .onDisappear {
            cleanupKeyMonitor()
            cancelVoiceRecording()
            publishVoiceRecordingState(false)
        }
    }

    private func requestClosePane() {
        #if os(iOS)
        tabManager.keyboardCoordinator.deactivateInputImmediately(reason: .routeModal)
        #endif
        showingCloseConfirmation = true
    }

    #if os(macOS)
    private func macPaneView(
        paneId: UUID,
        position: MacTerminalPaneChromePosition
    ) -> some View {
        TerminalPaneView(
            paneId: paneId,
            server: server,
            tabManager: tabManager,
            securityActions: securityActions,
            isFocused: tab.focusedPaneId == paneId,
            isTabSelected: isSelected,
            onFocus: { focusPane(paneId) },
            onProcessExit: { handlePaneExit(paneId: paneId) },
            terminalContextMenuActions: terminalContextMenuActions(for: paneId),
            onPaneKeyboardShortcut: handleSplitCommand,
            appearance: appearance,
            showsVoiceButton: TerminalVoiceButtonVisibilityPolicy.isVisible(
                settingEnabled: voiceSettingsStore.settings.terminalVoiceButtonEnabled,
                tabSelected: isSelected,
                paneFocused: tab.focusedPaneId == paneId,
                recording: showingVoiceRecording
            ),
            onVoiceTrigger: { toggleVoiceRecording(style: $0) },
            composerVoice: voiceSettingsStore.settings.terminalVoiceButtonEnabled ? TerminalComposerVoiceInput(
                phase: tab.focusedPaneId == paneId ? voiceRecordingOperation.phase : .idle,
                audioLevel: audioService.audioLevel,
                duration: audioService.recordingDuration,
                toggle: { toggleVoiceRecording(style: .panel) },
                cancel: cancelVoiceRecording
            ) : nil,
            macChromePosition: position,
            macFallbackTitle: tab.title,
            macIsSplitZoomed: isSplitZoomed,
            macCanSplitRight: tabManager.canPerformSplitCommand(.splitRight, in: tab),
            macCanSplitDown: tabManager.canPerformSplitCommand(.splitDown, in: tab),
            macCanToggleZoom: tabManager.canPerformSplitCommand(.toggleZoom, in: tab),
            macCanClosePane: tabManager.canPerformSplitCommand(.closeFocusedPane, in: tab),
            macChromeActions: macPaneChromeActions
        )
    }
    #endif

    #if os(iOS)
    // MARK: - Render Split Tree

    private func renderNode(
        _ node: TerminalSplitNode,
        isTopLeft: Bool = true,
        isTopEdge: Bool = true
    ) -> AnyView {
        switch node {
        case .leaf(let paneId):
            return renderPane(
                paneId,
                hasSplits: tab.hasSplits,
                isTopLeft: isTopLeft,
                isTopEdge: isTopEdge
            )

        case .split(let split):
            let currentNode = node
            let ratioBinding = Binding<CGFloat>(
                get: { CGFloat(split.ratio) },
                set: { newRatio in
                    updateRatio(node: currentNode, newRatio: Double(newRatio))
                }
            )
            let firstTopLeft = isTopLeft
            let firstTopEdge = isTopEdge
            let secondTopLeft = false
            let secondTopEdge = split.direction == .horizontal ? isTopEdge : false

            return AnyView(
                SplitView(
                    split.direction == .horizontal ? .horizontal : .vertical,
                    ratioBinding,
                    dividerColor: dividerColor,
                    left: {
                        renderNode(
                            split.left,
                            isTopLeft: firstTopLeft,
                            isTopEdge: firstTopEdge
                        )
                    },
                    right: {
                        renderNode(
                            split.right,
                            isTopLeft: secondTopLeft,
                            isTopEdge: secondTopEdge
                        )
                    },
                    onEqualize: { equalizeLayout() }
                )
            )
        }
    }

    private func renderPane(
        _ paneId: UUID,
        hasSplits: Bool = false,
        isTopLeft: Bool = true,
        isTopEdge: Bool = true
    ) -> AnyView {
        return AnyView(
            TerminalPaneView(
                paneId: paneId,
                server: server,
                tabManager: tabManager,
                securityActions: securityActions,
                isFocused: tab.focusedPaneId == paneId,
                isTabSelected: isSelected,
                onFocus: { focusPane(paneId) },
                onProcessExit: { handlePaneExit(paneId: paneId) },
                terminalContextMenuActions: terminalContextMenuActions(for: paneId),
                onPaneKeyboardShortcut: handleSplitCommand,
                appearance: appearance,
                showsVoiceButton: TerminalVoiceButtonVisibilityPolicy.isVisible(
                    settingEnabled: voiceSettingsStore.settings.terminalVoiceButtonEnabled,
                    tabSelected: isSelected,
                    paneFocused: tab.focusedPaneId == paneId,
                    recording: showingVoiceRecording
                ),
                onVoiceTrigger: { toggleVoiceRecording(style: $0) },
                composerVoice: voiceSettingsStore.settings.terminalVoiceButtonEnabled ? TerminalComposerVoiceInput(
                    phase: tab.focusedPaneId == paneId ? voiceRecordingOperation.phase : .idle,
                    audioLevel: audioService.audioLevel,
                    duration: audioService.recordingDuration,
                    toggle: { toggleVoiceRecording(style: .panel) },
                    cancel: cancelVoiceRecording
                ) : nil
            )
            .id("\(paneId)-\(layoutVersion)")
        )
    }
    #endif

    // MARK: - Actions

    private func focusPane(_ paneId: UUID) {
        tabManager.focusPane(in: tab, paneId: paneId)
    }

    private func updateRatio(node: TerminalSplitNode, newRatio: Double) {
        tabManager.updateSplitRatio(in: tab, node: node, ratio: newRatio)
    }

    private func equalizeLayout() {
        tabManager.equalizeSplitLayout(in: tab)
    }

    private func handlePaneExit(paneId: UUID) {
        let startToken = tabManager.transportCoordinator.connectionOwnershipToken(for: paneId)
        tabManager.updatePaneState(paneId, connectionState: .disconnected)
        guard let startToken else { return }
        Task {
            await tabManager.transportCoordinator.unregisterSSHClient(
                for: paneId,
                ifOwnedBy: startToken
            )
        }
    }

    // MARK: - Split Actions

    private func splitPane(_ paneId: UUID, placement: TerminalSplitPlacement) {
        guard storeManager.allowsProFeatures else {
            showingSplitPaneUpgradeAlert = true
            return
        }
        focusPane(paneId)
        let newPaneId: UUID?
        switch placement {
        case .right:
            newPaneId = tabManager.splitRight(
                tab: tab,
                paneId: paneId,
                hasProAccess: storeManager.allowsProFeatures
            )
        case .left:
            newPaneId = tabManager.splitLeft(
                tab: tab,
                paneId: paneId,
                hasProAccess: storeManager.allowsProFeatures
            )
        case .down:
            newPaneId = tabManager.splitDown(
                tab: tab,
                paneId: paneId,
                hasProAccess: storeManager.allowsProFeatures
            )
        case .up:
            newPaneId = tabManager.splitUp(
                tab: tab,
                paneId: paneId,
                hasProAccess: storeManager.allowsProFeatures
            )
        }
        guard newPaneId != nil else { return }
        #if os(iOS)
        layoutVersion += 1
        #endif
    }

    private func terminalContextMenuActions(for paneId: UUID) -> TerminalContextMenuActions {
        TerminalContextMenuActions(
            focus: { focusPane(paneId) },
            splitRight: { splitPane(paneId, placement: .right) },
            splitLeft: { splitPane(paneId, placement: .left) },
            splitDown: { splitPane(paneId, placement: .down) },
            splitUp: { splitPane(paneId, placement: .up) },
            currentTitle: {
                tabManager.titleStore.displayTitle(forPane: paneId, fallback: tab.title) ?? tab.title
            },
            setTitle: { title in
                tabManager.setPaneTitleOverride(title, for: paneId)
            }
        )
    }

    func closeCurrentPane() {
        #if os(macOS)
        if let onAnimatedClose = macPaneChromeActions?.onAnimatedClosePane {
            onAnimatedClose(tab, tab.focusedPaneId)
            return
        }
        #endif
        tabManager.closePane(tab: tab, paneId: tab.focusedPaneId)
    }

    private func handleSplitCommand(_ command: TerminalSplitCommand) {
        switch tabManager.performSplitCommand(
            command,
            in: tab,
            hasProAccess: storeManager.allowsProFeatures
        ) {
        case .performed:
            #if os(iOS)
            if command.createsPane {
                layoutVersion += 1
            }
            #endif
        case .requiresUpgrade:
            showingSplitPaneUpgradeAlert = true
        case .requiresCloseConfirmation:
            requestClosePane()
        case .unavailable:
            break
        }
    }

    // MARK: - Voice Input

    private var voiceOverlay: some View {
        VoiceRecordingView(
            audioService: audioService,
            onStop: { finishVoiceRecording() },
            onCancel: {
                cancelVoiceRecording()
            },
            isProcessing: voiceProcessing
        )
    }

    private var shouldShowVoiceOverlay: Bool {
        guard isSelected, hasFocusedTerminal, showingVoiceRecording, voiceDraftTarget == nil else { return false }
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom != .phone
                || tabManager.presentationState.voicePresentation(for: tab.focusedPaneId).showsRecordingPanel
        else { return false }
        return tabManager.sessionState
            .paneState(for: tab.focusedPaneId)?.connectionState.isConnected == true
        #else
        return true
        #endif
    }

    private var platformVoiceOverlay: some View {
        #if os(iOS)
        voiceOverlay
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.horizontal, 16)
            .padding(.bottom, 0)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .zIndex(1)
        #else
        voiceOverlay
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        #endif
    }

    #if os(macOS)
    private func updateKeyMonitor() {
        if isSelected {
            setupKeyMonitor()
        } else {
            cleanupKeyMonitor()
        }
    }

    private func setupKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [self] event in
            handleMonitoredKeyDown(event)
        }
    }

    private func cleanupKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func handleMonitoredKeyDown(_ event: NSEvent) -> NSEvent? {
        handleVoiceShortcut(event)
    }

    private func handleVoiceShortcut(_ event: NSEvent) -> NSEvent? {
        guard isSelected else { return event }

        let keyCodeEscape: UInt16 = 53
        let keyCodeReturn: UInt16 = 36

        if showingVoiceRecording {
            if event.keyCode == keyCodeEscape {
                cancelVoiceRecording()
                return nil
            }
            if event.keyCode == keyCodeReturn {
                toggleVoiceRecording()
                return nil
            }
        }

        guard MacTerminalShortcut.toggleVoiceRecording.matches(event) else {
            return event
        }
        toggleVoiceRecording()
        return nil
    }
    #else
    private func updateKeyMonitor() {}
    private func cleanupKeyMonitor() {}
    #endif

    private func toggleVoiceRecording(style: TerminalVoicePresentationState.RecordingStyle = .panel) {
        if showingVoiceRecording {
            finishVoiceRecording()
        } else {
            startVoiceRecording(style: style)
        }
    }

    private func startVoiceRecording(style: TerminalVoicePresentationState.RecordingStyle) {
        let composer = tabManager.richPasteRuntimeStore.runtime(for: tab.focusedPaneId, tabManager: tabManager).composer
        voiceDraftTarget = composer.mode == .chat ? composer : nil
        #if os(iOS)
        tabManager.presentationState.applyVoiceEvent(.recordingStarted(style), for: tab.focusedPaneId)
        #endif
        audioService.cancelRecording()
        #if os(iOS)
        let terminal = focusedTerminal
        let lifecycleState: @MainActor @Sendable () -> AudioCaptureLifecycleState = { [weak terminal] in
            AudioCaptureLifecycleState(
                applicationIsActive: UIApplication.shared.applicationState == .active,
                sceneIsActive: terminal?.window?.windowScene?.activationState == .foregroundActive
            )
        }
        #else
        let lifecycleState: @MainActor @Sendable () -> AudioCaptureLifecycleState = {
            AudioCaptureLifecycleState(
                applicationIsActive: NSApplication.shared.isActive,
                sceneIsActive: NSApplication.shared.isActive
            )
        }
        #endif
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            startVoiceRecordingOperation(lifecycleState: lifecycleState)
        }
    }

    private func startVoiceRecordingOperation(
        lifecycleState: @escaping @MainActor @Sendable () -> AudioCaptureLifecycleState
    ) {
        voiceRecordingOperation.startRecording(
            operation: { [audioService] operationID in
                try await audioService.startRecording(
                    operationID: operationID,
                    lifecycleState: lifecycleState
                )
            },
            onStarted: {},
            onFailure: { error in
                voiceDraftTarget = nil
                publishVoiceRecordingState(false)
                if let recordingError = error as? AudioService.RecordingError {
                    permissionErrorMessage = recordingError.localizedDescription
                } else {
                    permissionErrorMessage = error.localizedDescription
                }
                showingPermissionError = true
            }
        )
    }

    private func cancelVoiceRecording() {
        voiceDraftTarget = nil
        voiceRecordingOperation.cancel()
        audioService.cancelRecording()
        publishVoiceRecordingState(false)
    }

    private func finishVoiceRecording() {
        guard !voiceProcessing else { return }
        let draftTarget = voiceDraftTarget
        voiceRecordingOperation.startProcessing(
            operation: { [audioService] operationID in
                await audioService.stopRecording(operationID: operationID)
            },
            onSuccess: { text in
                let fallback = text.isEmpty ? audioService.partialTranscription : text
                if let draftTarget {
                    draftTarget.appendTranscription(fallback)
                } else {
                    sendTranscriptionToTerminal(fallback)
                }
                voiceDraftTarget = nil
                publishVoiceRecordingState(false)
            },
            onFailure: { error in
                voiceDraftTarget = nil
                publishVoiceRecordingState(false)
                permissionErrorMessage = error.localizedDescription
                showingPermissionError = true
            }
        )
    }

    private func sendTranscriptionToTerminal(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let terminal = focusedTerminal else { return }
        let paneId = tab.focusedPaneId
        #if os(iOS)
        let shouldShowReturnControl = tabManager.keyboardCoordinator.isUserHidden
        #endif
        terminal.sendText(trimmed)
        #if os(iOS)
        if shouldShowReturnControl {
            tabManager.presentationState.applyVoiceEvent(.transcriptionSent, for: paneId)
        }
        #endif
    }

    private func publishVoiceRecordingState(_ isRecording: Bool) {
        #if os(iOS)
        for paneId in tab.allPaneIds where !isRecording || paneId != tab.focusedPaneId {
            tabManager.presentationState.applyVoiceEvent(.recordingStopped, for: paneId)
        }
        #endif
    }
}

// MARK: - Terminal Pane View

/// Renders a single terminal pane (leaf in split tree)
struct TerminalPaneView: View {
    let paneId: UUID
    let server: Server
    let tabManager: TerminalTabManager
    @StateObject private var panePresentation: TerminalPanePresentationProjection
    @ObservedObject private var reconnectCoordinator: TerminalReconnectCoordinator
    @ObservedObject private var remoteSessionCoordinator: TerminalRemoteSessionCoordinator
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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @StateObject private var linkCoordinator = TerminalLinkCoordinator()
    @State private var isReady = false
    @State private var credentials: ServerCredentials?
    @State private var credentialLoadErrorMessage: String?
    @State private var showingRemoteSessionSetupPrompt = false
    @State private var moshServerMaintenancePrompt: MoshServerMaintenanceAction?
    @State private var isInstallingMosh = false
    @State private var operationNotice: NoticeItem?
    @State private var dismissFallbackBanner = false
    @StateObject private var connectWatchdog = TerminalConnectionWatchdog()
    @State private var securityApprovalRequest: ServerSecurityApprovalRequest?
    @ObservedObject private var richPasteUI: TerminalRichPasteUIModel

    @AppStorage(TerminalDefaults.sshAutoReconnectKey) private var autoReconnectEnabled = true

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

    private var paneState: TerminalPanePresentationState? {
        panePresentation.state
    }

    private var connectionState: ConnectionState {
        paneState?.connectionState ?? .idle
    }

    private var reconnectInFlight: Bool {
        reconnectAttempt != nil
    }

    private var reconnectAttempt: TerminalReconnectCoordinator.Attempt? {
        reconnectCoordinator.attempt(for: paneId)
    }

    private var connectionGeneration: UUID {
        reconnectCoordinator.connectionGeneration(for: paneId)
    }

    private var credentialBinding: ServerCredentialBinding {
        ServerCredentialBinding(server: server)
    }

    private var showingSecurityApproval: Binding<Bool> {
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
    private var shouldFocus: Bool {
        isTabSelected && isFocused
    }

    /// Check if terminal already exists (reuse case)
    private var terminalExists: Bool {
        tabManager.terminalSurfaceStore.surface(for: paneId) != nil
    }

    private var fallbackBannerMessage: String? {
        guard paneState?.activeTransport == .sshFallback else { return nil }
        guard !dismissFallbackBanner else { return nil }
        return paneState?.moshFallbackReason?.bannerMessage ?? String(localized: "Using SSH fallback for this session.")
    }

    private var offeredMoshServerMaintenance: MoshServerMaintenanceAction? {
        guard server.connectionMode == .mosh else { return nil }
        guard paneState?.activeTransport == .sshFallback else { return nil }
        return paneState?.transportState.moshServerMaintenanceAction
    }

    private var showingMoshServerMaintenancePrompt: Binding<Bool> {
        Binding(
            get: { moshServerMaintenancePrompt != nil },
            set: { isPresented in
                if !isPresented {
                    moshServerMaintenancePrompt = nil
                }
            }
        )
    }

    private var moshServerPromptTitle: String {
        switch moshServerMaintenancePrompt {
        case .repair:
            return String(localized: "Repair mosh-server?")
        case .install, .none:
            return String(localized: "Install mosh-server?")
        }
    }

    private var moshServerPromptAction: String {
        switch moshServerMaintenancePrompt ?? offeredMoshServerMaintenance {
        case .repair:
            return String(localized: "Repair")
        case .install, .none:
            return String(localized: "Install")
        }
    }

    private var moshServerPromptMessage: String {
        switch moshServerMaintenancePrompt {
        case .repair:
            return String(localized: "Mosh is selected, but the installed mosh-server cannot run. Repair its package installation and reconnect?")
        case .install, .none:
            return String(localized: "Mosh is selected for this server, but mosh-server is missing on the host.")
        }
    }

    private var shouldShowMoshDurabilityHint: Bool {
        guard server.connectionMode == .mosh else { return false }
        return paneState?.remoteSessionStatus == .off
    }

    private var shouldUseReconnectBannerPresentation: Bool {
        TerminalConnectionPresentationPolicy.usesReconnectBanner(
            connectionState: connectionState,
            hasEstablishedConnection: paneState?.hasEstablishedConnection == true,
            automaticReconnectAllowed: automaticReconnectAllowed,
            isReconnectPreparationInFlight: reconnectInFlight
        )
    }

    private var automaticReconnectAllowed: Bool {
        guard autoReconnectEnabled else { return false }
        if case .failed = connectionState {
            return paneState?.disconnectReason?.allowsAutomaticReconnect == true
        }
        return paneState?.disconnectReason?.allowsAutomaticReconnect ?? true
    }

    private var isAwaitingRemoteSessionSelection: Bool {
        remoteSessionCoordinator.attachPrompt?.paneId == paneId
    }

    private var remoteSessionBackendMetadata: RemoteSessionBackendMetadata? {
        let identifier = remoteSessionCoordinator.backendIdentifier(for: server.id)
        return remoteSessionCoordinator.backendMetadata.first { $0.identifier == identifier }
    }

    private var remoteSessionBackendName: String {
        let identifier = remoteSessionCoordinator.backendIdentifier(for: server.id)
        return remoteSessionBackendMetadata?.displayName ?? identifier.rawValue
    }

    private var remoteSessionSetupTitle: String {
        paneState?.remoteSessionStatus.setupPromptTitle(backendName: remoteSessionBackendName) ?? ""
    }

    private var remoteSessionSetupMessage: String {
        paneState?.remoteSessionStatus.setupPromptMessage(backendName: remoteSessionBackendName) ?? ""
    }

    private var noticeSurfaceStyle: NoticeSurfaceStyle {
        .terminal(
            backgroundColor: Color.fromHex(appearance.activeTheme.palette.backgroundHex),
            foregroundColor: Color.fromHex(appearance.activeTheme.palette.foregroundHex)
        )
    }

    private var disconnectedStatusMessage: String? {
        if let message = paneState?.disconnectReason?.statusMessage {
            return message
        }

        if paneState?.remoteSessionStatus.indicatesPersistentSession == true {
            return String(localized: "The remote session is still running on the server.")
        }

        if shouldShowMoshDurabilityHint {
            return String(localized: "Without session persistence, app backgrounding can interrupt running commands.")
        }

        return nil
    }

    private var connectionStatusPresentation: TerminalConnectionStatusPresentation {
        .resolve(
            credentialLoadErrorMessage: credentialLoadErrorMessage,
            connectionState: connectionState,
            serverName: server.name,
            hasEstablishedConnection: paneState?.hasEstablishedConnection == true,
            automaticReconnectAllowed: automaticReconnectAllowed,
            isReconnectPreparationInFlight: reconnectInFlight,
            isAwaitingRemoteSessionSelection: isAwaitingRemoteSessionSelection,
            terminalExists: terminalExists,
            isReady: isReady,
            disconnectedMessage: disconnectedStatusMessage
        )
    }

    private var reconnectBannerMessage: String? {
        guard shouldUseReconnectBannerPresentation else { return nil }

        if reconnectAttempt?.phase == .waitingForNetwork {
            return String(localized: "Waiting for network…")
        }

        if case .reconnecting(let attempt) = connectionState {
            return String(format: String(localized: "Reconnecting (attempt %lld)…"), Int64(attempt))
        }

        return String(localized: "Reconnecting…")
    }

    private var topBannerNotice: NoticeItem? {
        if let reconnectBannerMessage {
            return NoticeItem(
                id: "pane-reconnect-\(paneId.uuidString)",
                lane: .topBanner,
                level: .warning,
                leading: .activity,
                message: reconnectBannerMessage
            )
        }

        if let fallbackBannerMessage {
            let maintenanceAction = offeredMoshServerMaintenance.map { action in
                NoticeAction(
                    id: "pane-mosh-maintenance-\(paneId.uuidString)",
                    title: moshServerPromptAction,
                    handler: { moshServerMaintenancePrompt = action }
                )
            }
            return NoticeItem(
                id: "pane-fallback-\(paneId.uuidString)",
                lane: .topBanner,
                level: .warning,
                leading: .icon("arrow.trianglehead.2.clockwise"),
                message: fallbackBannerMessage,
                detail: paneState?.moshFallbackDiagnostics?.copyText,
                action: maintenanceAction,
                dismissAction: { dismissFallbackBanner = true }
            )
        }

        return richPasteUI.topBannerNotice
    }

    private var bottomOperationNotice: NoticeItem? {
        if isInstallingMosh {
            return NoticeItem(
                id: "pane-mosh-install-\(paneId.uuidString)",
                lane: .bottomOperation,
                level: .info,
                leading: .activity,
                title: String(localized: "Installing mosh-server"),
                message: String(localized: "Preparing the remote host for Mosh.")
            )
        }

        if let operationNotice {
            return operationNotice
        }

        return richPasteUI.bottomOperationNotice
    }

    private var voiceTriggerBottomInset: CGFloat {
        bottomOperationNotice == nil ? 0 : 104
    }

    var body: some View {
        let terminalBackground = Color.fromHex(appearance.activeTheme.palette.backgroundHex)
        let terminalForeground = Color.fromHex(appearance.activeTheme.palette.foregroundHex)
        #if os(macOS)
        let isInactiveSplitPane = macChromePosition.hasSplits && !isFocused
        #endif

        VStack(spacing: 0) {
            #if os(macOS)
            MacTerminalPaneHeaderBar(
                paneId: paneId,
                server: server,
                fallbackTitle: macFallbackTitle,
                position: macChromePosition,
                isFocused: isFocused,
                isSplitZoomed: macIsSplitZoomed,
                connectionState: connectionState,
                backgroundColor: terminalBackground,
                foregroundColor: terminalForeground,
                titleStore: tabManager.titleStore,
                canSplitRight: macCanSplitRight,
                canSplitDown: macCanSplitDown,
                canToggleZoom: macCanToggleZoom,
                canClosePane: macCanClosePane,
                chromeActions: macChromeActions,
                onFocus: onFocus,
                onSplitCommand: { command in
                    if !isFocused {
                        onFocus()
                    }
                    onPaneKeyboardShortcut(command)
                }
            )
            #endif

            NoticeHost(
                topBanner: topBannerNotice,
                bottomOperation: bottomOperationNotice,
                bannerSurfaceStyle: noticeSurfaceStyle,
                operationSurfaceStyle: noticeSurfaceStyle
            ) {
                ZStack {
                    terminalBackground

                    if ghosttyApp.readiness == .ready, let credentials = credentials {
                        terminalSurface(credentials: credentials)
                    }

                TerminalConnectionStatusView(
                    presentation: connectionStatusPresentation,
                    connectionAttemptID: connectWatchdog.token,
                    surfaceStyle: noticeSurfaceStyle,
                    isActive: shouldFocus,
                    onRetry: retryConnection,
                    onTrustNewHostKey: presentHostKeyTrustConfirmation
                )

                if shouldShowFloatingVoiceButton {
                    voiceTriggerButton
                        .padding(.bottom, voiceTriggerBottomInset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .transition(.opacity)
                }

                #if os(macOS)
                if isInactiveSplitPane {
                    terminalBackground
                        .opacity(0.38)
                        .allowsHitTesting(false)
                }
                #endif
            }
        }
        .overlay(alignment: .top) {
            TerminalProgressOverlay(store: tabManager.presentationState.progress, paneId: paneId)
        }
        #if os(iOS)
        .opacity(isFocused ? 1.0 : 0.7)
        #endif
        }
        .clipped()
        .task {
            ghosttyApp.startIfNeeded(appearance: appearance)
            // If terminal exists, mark ready immediately
            if terminalExists {
                isReady = true
            }
            loadCredentials()

            showingRemoteSessionSetupPrompt = RemoteSessionSetupPromptPolicy.shouldPresent(
                for: paneState?.remoteSessionStatus,
                installationGuideURL: remoteSessionBackendMetadata?.installationGuideURL
            )
            startConnectWatchdog()
            reconcileAutomaticReconnect()
        }
        .onChange(of: scenePhase) { _ in
            reconcileAutomaticReconnect()
        }
        .onChange(of: autoReconnectEnabled) { _ in
            reconcileAutomaticReconnect()
        }
        .onChange(of: isReady) { _ in
            startConnectWatchdog()
        }
        .onChange(of: connectionState) { state in
            if state.isConnecting || state.isConnected {
                reconnectCoordinator.cancelAutomaticRetry(for: paneId)
                startConnectWatchdog()
            } else if case .disconnected = state {
                connectWatchdog.cancel()
                reconcileAutomaticReconnect()
            } else if case .failed = state {
                connectWatchdog.cancel()
            }
        }
        .onChange(of: connectionGeneration) { _ in
            isReady = false
            startConnectWatchdog()
        }
        .onChange(of: credentialBinding) { _ in
            credentials = nil
            loadCredentials()
        }
        .onChange(of: paneState?.remoteSessionStatus) { status in
            showingRemoteSessionSetupPrompt = RemoteSessionSetupPromptPolicy.shouldPresent(
                for: status,
                installationGuideURL: remoteSessionBackendMetadata?.installationGuideURL
            )
        }
        .onChange(of: isAwaitingRemoteSessionSelection) { isAwaitingSelection in
            if !isAwaitingSelection {
                startConnectWatchdog()
            } else {
                connectWatchdog.cancel()
            }
        }
        .onChange(of: paneState?.moshFallbackReason) { _ in
            if paneState?.activeTransport == .sshFallback {
                dismissFallbackBanner = false
            }
            if offeredMoshServerMaintenance == nil {
                moshServerMaintenancePrompt = nil
            }
        }
        .onChange(of: paneState?.activeTransport) { transport in
            dismissFallbackBanner = transport != .sshFallback ? false : dismissFallbackBanner
            if transport != .sshFallback {
                moshServerMaintenancePrompt = nil
            }
        }
        .task(id: paneState?.activeTransport == .sshFallback ? paneState?.moshFallbackReason : nil) {
            guard paneState?.activeTransport == .sshFallback else { return }
            dismissFallbackBanner = false
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            dismissFallbackBanner = true
        }
        .onDisappear {
            reconnectCoordinator.removeAutomaticReconnectContext(for: paneId)
            connectWatchdog.cancel()
        }
        .alert(remoteSessionSetupTitle, isPresented: $showingRemoteSessionSetupPrompt) {
            Button("Open Installation Guide") {
                handleRemoteSessionInstallation()
            }
            Button("Continue without persistence", role: .cancel) {
                continueWithoutRemoteSession()
            }
        } message: {
            Text(remoteSessionSetupMessage)
        }
        .alert(moshServerPromptTitle, isPresented: showingMoshServerMaintenancePrompt) {
            Button(moshServerPromptAction) {
                Task {
                    await installMoshServerAndReconnect()
                }
            }
            Button("Continue with SSH", role: .cancel) {}
        } message: {
            Text(moshServerPromptMessage)
        }
        .sshHostKeyTrustAlert(
            request: securityApprovalRequest,
            isPresented: showingSecurityApproval,
            onCancel: rejectHostKeyChallenge,
            onApprove: approveHostKeyChallengeAndRetry
        )
        .terminalRichPastePrompt(using: richPasteUI)
        .modifier(TerminalLinkConfirmationModifier(coordinator: linkCoordinator, isActive: shouldFocus))
    }

    private var shouldShowFloatingVoiceButton: Bool {
        #if os(macOS)
        showsVoiceButton && isFocused && isTabSelected && connectionState.isConnected
        #else
        false
        #endif
    }

    @ViewBuilder
    private func terminalSurface(credentials: ServerCredentials) -> some View {
        #if os(iOS)
        RemoteTerminalPaneWrapper(
            paneId: paneId,
            server: server,
            credentials: credentials,
            tabManager: tabManager,
            isActive: shouldFocus,
            terminalContextMenuActions: terminalContextMenuActions,
            onPaneKeyboardShortcut: onPaneKeyboardShortcut,
            onProcessExit: onProcessExit,
            onReady: { isReady = true },
            onOpenLink: linkCoordinator.request,
            showsVoiceAccessoryButton: TerminalVoiceButtonVisibilityPolicy.isAccessoryVisible(
                settingEnabled: composerVoice != nil,
                recording: composerVoice?.phase.isActive == true
            ),
            onVoiceTrigger: voiceTriggerHandlerForTerminal,
            onSceneActivation: reconcileAutomaticReconnect,
            acceptsInput: connectionState.isConnected,
            isPaneFocused: isFocused,
            composerVoice: composerVoice,
            composer: tabManager.richPasteRuntimeStore.runtime(for: paneId, tabManager: tabManager).composer
        )
        .terminalKeyboardAvoidance(
            focusedPaneId: shouldFocus ? paneId : nil,
            paneIds: [paneId],
            terminalSurfaceChange: tabManager.terminalSurfaceStore.latestChange,
            terminalProvider: { tabManager.terminalSurfaceStore.ghosttySurface(for: $0) },
            keyboardCoordinator: tabManager.keyboardCoordinator
        )
        .id(connectionGeneration)
        .allowsHitTesting(connectionState.isConnected)
        #else
        RemoteTerminalPaneWrapper(
            paneId: paneId,
            server: server,
            credentials: credentials,
            tabManager: tabManager,
            isActive: shouldFocus,
            terminalContextMenuActions: terminalContextMenuActions,
            onProcessExit: onProcessExit,
            onReady: { isReady = true },
            onOpenLink: linkCoordinator.request
        )
        .id(connectionGeneration)
        .contentShape(Rectangle())
        .onTapGesture { onFocus() }
        #endif
    }

    private var voiceTriggerHandlerForTerminal: ((TerminalVoicePresentationState.RecordingStyle) -> Void)? {
        #if os(iOS)
        guard isTabSelected, isFocused else { return nil }
        return { style in
            guard connectionState.isConnected, isReady else { return }
            onVoiceTrigger(style)
        }
        #else
        guard showsVoiceButton, connectionState.isConnected, isReady else { return nil }
        return onVoiceTrigger
        #endif
    }

    private func continueWithoutRemoteSession() {
        remoteSessionCoordinator.disable(for: server.id)
    }

    private func handleRemoteSessionInstallation() {
        guard let url = remoteSessionBackendMetadata?.installationGuideURL else { return }
        openURL(url)
    }

    private func presentHostKeyTrustConfirmation() {
        securityApprovalRequest = securityActions.pendingHostKeyApproval(server)
    }

    private func rejectHostKeyChallenge(_ request: ServerSecurityApprovalRequest) {
        securityActions.reject(request)
        if securityApprovalRequest == request {
            securityApprovalRequest = nil
        }
    }

    private func approveHostKeyChallengeAndRetry(_ request: ServerSecurityApprovalRequest) {
        switch securityActions.approve(request, server) {
        case .approved:
            if securityApprovalRequest == request {
                securityApprovalRequest = nil
            }
            retryConnection()
        case .failed:
            credentialLoadErrorMessage = String(
                localized: "SSH host key approval expired. Try again."
            )
            if securityApprovalRequest == request {
                securityApprovalRequest = nil
            }
        }
    }

    private func loadCredentials() {
        do {
            credentials = try securityActions.loadCredentials(server)
            credentialLoadErrorMessage = nil
        } catch {
            credentials = nil
            credentialLoadErrorMessage = String(localized: "Failed to load credentials")
        }
    }

    private func reconcileAutomaticReconnect() {
        reconnectCoordinator.reconcileAutomaticReconnect(
            for: paneId,
            sceneIsActive: foregroundSceneIsActive,
            automaticReconnectAllowed: automaticReconnectAllowed
        )
    }

    private func retryConnection() {
        reconnectCoordinator.cancelAutomaticRetry(for: paneId)
        guard reconnectAttempt == nil else { return }
        guard !connectionState.isConnecting else { return }
        connectWatchdog.cancel()
        credentialLoadErrorMessage = nil
        operationNotice = nil
        if credentials?.isAuthorized(for: server) != true {
            credentials = nil
            loadCredentials()
            guard credentials != nil else { return }
        }
        tabManager.clearMoshFallbackDiagnostics(for: paneId)
        _ = reconnectCoordinator.request(
            for: paneId,
            requiresReadyNetwork: false
        )
    }

    private var foregroundSceneIsActive: Bool {
        #if os(iOS)
        let windowSceneIsActive = tabManager.terminalSurfaceStore
            .surface(for: paneId)?
            .isHostingSceneActive
        return TerminalSceneActivityPolicy.isActive(
            environmentIsActive: scenePhase == .active,
            windowSceneIsActive: windowSceneIsActive
        )
        #else
        return scenePhase == .active
        #endif
    }

    private func startConnectWatchdog() {
        guard TerminalConnectionWatchdogPolicy.shouldMonitor(
            connectionState: connectionState,
            isReady: isReady,
            terminalExists: terminalExists,
            isAwaitingUserSelection: isAwaitingRemoteSessionSelection
        ) else {
            connectWatchdog.cancel()
            return
        }
        connectWatchdog.replace {
            guard !isAwaitingRemoteSessionSelection else { return }
            let stillConnecting = connectionState.isConnecting
            let stillConnectedWithoutTerminal = connectionState.isConnected && !isReady && !terminalExists
            guard stillConnecting || stillConnectedWithoutTerminal else { return }

            if stillConnectedWithoutTerminal {
                tabManager.updatePaneState(paneId, connectionState: .disconnected)
                retryConnection()
                return
            }

            if tabManager.transportCoordinator.hasLiveTransport(for: paneId), connectionState.isConnected {
                tabManager.updatePaneState(paneId, connectionState: .connected)
                return
            }

            let inFlight = tabManager.transportCoordinator.isTransportStartInFlight(for: paneId)
            if inFlight {
                // Keep polling while a shell start is still in flight so stale locks
                // and hung attempts are eventually surfaced to the user.
                startConnectWatchdog()
                return
            }

            tabManager.updatePaneState(
                paneId,
                connectionState: .failed(.reconnectTimedOut)
            )
        }
    }

    @MainActor
    private func installMoshServerAndReconnect() async {
        guard !isInstallingMosh else { return }
        isInstallingMosh = true
        defer { isInstallingMosh = false }

        do {
            try await tabManager.transportCoordinator.installMoshServer(for: paneId)
            operationNotice = nil
            retryConnection()
        } catch {
            operationNotice = NoticeItem(
                id: "pane-mosh-install-error-\(paneId.uuidString)",
                lane: .bottomOperation,
                level: .error,
                leading: .icon("xmark.octagon.fill"),
                title: String(localized: "mosh-server install failed"),
                message: error.localizedDescription,
                dismissAction: { operationNotice = nil }
            )
        }
    }

    private var voiceTriggerButton: some View {
        Button {
            onVoiceTrigger(.panel)
        } label: {
            Image(systemName: "mic.fill")
                .font(.system(size: 16, weight: .semibold))
                .padding(10)
                .background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .help(Text("Voice input (Command+Shift+M)"))
        .padding(14)
    }
}
