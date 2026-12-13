import Foundation
import SwiftUI
import os.log
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension TerminalPaneView {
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

    @ViewBuilder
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
}
