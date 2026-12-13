import SwiftUI
#if os(iOS)
import UIKit

extension ServerTerminalRoute {
    func performSessionCommand(_ command: TerminalSessionCommand) {
        switch command {
        case .sessions:
            presentRouteSheet(.sessions)
        case .find:
            focusedTerminal?.showFindNavigator()
        case .keyboard:
            performKeyboardCommandForFocusedTerminal()
        case .toggleZen:
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                isZenModeEnabled.toggle()
            }
        case .settings:
            presentRouteSheet(.settings)
        case .disconnect:
            if let server = selectedServer {
                statsDependencies.runtimeStore.releaseCollector(for: server.id)
                disconnect(server)
            }
        }
    }

    func selectedViewBinding(for serverId: UUID) -> Binding<ConnectionViewTabID> {
        Binding(
            get: {
                availableTabs.effectiveView(
                    for: tabManager.connectionViewSelections.selection(for: serverId)
                )
            },
            set: { newValue in
                tabManager.sessionState.selectView(availableTabs.effectiveView(for: newValue), for: serverId)
            }
        )
    }

    /// Prefer the terminal's own UIKit scene because SwiftUI's scenePhase can
    /// lag under iPhone Mirroring and another foreground scene must not make
    /// this route appear active.
    private var terminalSceneActivation: TerminalKeyboardRouteActivationPolicy.SceneActivation {
        if let activationState = focusedTerminal?.window?.windowScene?.activationState {
            switch activationState {
            case .foregroundActive:
                return .foregroundActive
            case .foregroundInactive:
                return .foregroundInactive
            case .background, .unattached:
                return .background
            @unknown default:
                return .background
            }
        }

        switch scenePhase {
        case .active:
            return .foregroundActive
        case .inactive:
            return .foregroundInactive
        case .background:
            return .background
        @unknown default:
            return .background
        }
    }

    var isContentObscured: Bool {
        let terminalSceneIsActive: Bool
        switch terminalSceneActivation {
        case .foregroundActive:
            terminalSceneIsActive = true
        case .foregroundInactive, .background:
            terminalSceneIsActive = false
        }
        return AppContentProtectionPolicy.shouldObscureContent(
            sceneIsActive: terminalSceneIsActive,
            fullAppLockEnabled: appLockManager.fullAppLockEnabled,
            privacyModeEnabled: privacyModeEnabled,
            isAppLocked: appLockManager.isAppLocked
        )
    }

    private var keyboardPresentationOwnership: TerminalKeyboardRouteActivationPolicy.PresentationOwnership {
        presentedRouteSheet == nil && !isTerminalChildModalPresented
            ? .terminal
            : .routeModal
    }

    func updateTerminalChildModalPresentation(_ isPresented: Bool) {
        guard isTerminalChildModalPresented != isPresented else { return }
        isTerminalChildModalPresented = isPresented
        if isPresented {
            keyboardCoordinator.deactivateInputImmediately(reason: .routeModal)
        } else {
            updateTerminalRouteActivation()
        }
    }

    private var screenAwakeSceneIsInBackground: Bool {
        switch terminalSceneActivation {
        case .foregroundActive, .foregroundInactive:
            false
        case .background:
            true
        }
    }

    func handleSceneWillDeactivate(_ notification: Notification) {
        if let notifyingScene = notification.object as? UIScene,
           let terminalScene = focusedTerminal?.window?.windowScene,
           notifyingScene !== terminalScene {
            return
        }

        // Freeze the current grid before UIKit removes the software keyboard
        // and expands the terminal layout during the app-switch transition.
        focusedTerminal?.pauseRendering(
            preservingForegroundKeyboardGrid: keyboardCoordinator.softwareKeyboardEndFrame != nil
        )

        if keyboardCoordinator.activeInputMode == .chat,
           !appLockManager.fullAppLockEnabled, !appLockManager.isAppLocked {
            if let focusedPaneId {
                keyboardCoordinator.activeTerminalSceneWillDeactivate(for: focusedPaneId)
            }
        } else if AppContentProtectionPolicy.shouldPrepareForSceneDeactivation(
            fullAppLockEnabled: appLockManager.fullAppLockEnabled,
            privacyModeEnabled: privacyModeEnabled,
            isAppLocked: appLockManager.isAppLocked
        ) {
            keyboardCoordinator.deactivateInputImmediately()
        } else {
            if let focusedPaneId {
                keyboardCoordinator.activeTerminalSceneWillDeactivate(for: focusedPaneId)
            }
            updateTerminalRouteActivation()
        }
    }

    func handleSceneDidActivate(_ notification: Notification) {
        guard let notifyingScene = notification.object as? UIScene,
              let terminal = focusedTerminal,
              notifyingScene === terminal.window?.windowScene else {
            return
        }

        updateTerminalRouteActivation()
        guard let focusedPaneId else { return }
        keyboardCoordinator.activeTerminalSceneDidActivate(for: focusedPaneId)
    }

    func handleTerminalWindowKeyChange(_ notification: Notification) {
        guard let notifyingWindow = notification.object as? UIWindow,
              notifyingWindow === focusedTerminal?.window else {
            return
        }
        updateTerminalRouteActivation()
        if notifyingWindow.isKeyWindow,
           notifyingWindow.windowScene?.activationState == .foregroundActive,
           let focusedPaneId {
            keyboardCoordinator.activeTerminalSceneDidActivate(for: focusedPaneId)
        }
    }

    func updateTerminalRouteActivation() {
        let presentationOwnership = keyboardPresentationOwnership
        let effect = TerminalKeyboardRouteActivationPolicy.effect(
            routeVisible: isRouteVisible,
            terminalSelected: selectedView == .terminal,
            sceneActivation: terminalSceneActivation,
            windowOwnership: focusedTerminal?.window.map {
                $0.isKeyWindow ? .key : .notKey
            } ?? .unknown,
            presentationOwnership: presentationOwnership,
            contentObscured: isContentObscured,
            appLockRequired: appLockManager.fullAppLockEnabled || appLockManager.isAppLocked,
            inputMode: keyboardCoordinator.activeInputMode
        )

        screenAwakeCoordinator.update(
            isRequested: TerminalScreenAwakeCoordinator.shouldRequest(
                preferenceEnabled: keepScreenAwakeEnabled,
                routeVisible: isRouteVisible,
                terminalSelected: selectedView == .terminal,
                sceneIsInBackground: screenAwakeSceneIsInBackground
            ),
            for: screenAwakeRequestID
        )

        if effect == .suspend {
            if let focusedPaneId {
                keyboardCoordinator.activeTerminalSceneWillDeactivate(for: focusedPaneId)
            }
            return
        }

        if effect == .deactivate {
            if isContentObscured {
                keyboardCoordinator.deactivateInputImmediately()
                return
            }
            if presentationOwnership == .routeModal {
                keyboardCoordinator.deactivateInputImmediately(reason: .routeModal)
                return
            }
        }

        let activePaneId = effect == .activate ? focusedPaneId : nil

        keyboardCoordinator.setActivePane(activePaneId)
        keyboardCoordinator.setViewActive(effect == .activate)
        if let activePaneId {
            keyboardCoordinator.setFindNavigatorActive(
                isFocusedTerminalFindNavigatorVisible,
                for: activePaneId
            )
            if keyboardCoordinator.inputDeactivationRecoveryIsPending(for: activePaneId),
               let terminal = focusedTerminal {
                terminal.resumeRendering()
                keyboardCoordinator.activeTerminalContentDidBecomeVisible(for: activePaneId)
            }
        }
    }

    func dismissIfContextEnded() {
        guard !hasNavigationContext else { return }
        isZenModeEnabled = false
        leaveRoute()
    }

    func leaveRoute() {
        isZenModeEnabled = false
        tabManager.reconnectCoordinator.invalidatePreparations(forServer: route.serverId)
        keyboardCoordinator.relinquishRouteOwnershipForNavigation()
        onBack()
    }

    func reconcileZenMode() {
        isZenModeEnabled = TerminalZenModePolicy.resolvedEnabled(
            requested: isZenModeEnabled,
            hasRouteContext: hasNavigationContext
        )
    }

    func presentRouteSheet(_ sheet: PresentedRouteSheet) {
        // Publish ownership first: resigning input can synchronously deliver
        // window/focus callbacks which also evaluate route activation.
        presentedRouteSheet = sheet
        keyboardCoordinator.deactivateInputImmediately(reason: .routeModal)
    }

    private func performKeyboardCommandForFocusedTerminal() {
        guard selectedView == .terminal else { return }
        clearPendingVoiceReturnForFocusedPane()
        keyboardCoordinator.userRequestedKeyboardCommand()
        focusedTerminal?.dismissFindNavigator()
    }

    func clearPendingVoiceReturnForFocusedPane() {
        guard let focusedPaneId else { return }
        tabManager.presentationState.applyVoiceEvent(.pendingReturnDismissed, for: focusedPaneId)
    }

    func openNewTab(for server: Server, browseRex: Bool = false) {
        guard availableTabs.visibleTabs.contains(.terminal) else { return }
        Task {
            do {
                let tab = try await tabManager.openTab(for: server, browseRex: browseRex)
                tabManager.sessionState.selectView(availableTabs.effectiveView(for: .terminal), for: server.id)
                tabManager.sessionState.selectTab(tab.id, for: server.id)
            } catch SessionListActions.OpenError.tabLimit {
                showingTabLimitAlert = true
            } catch {
                // No-op: user cancelled biometric auth or open failed.
            }
        }
    }

    func openNewFileTab(for server: Server) {
        guard fileTabs.canOpenNewTab(
            for: server.id,
            hasProAccess: storeManager.allowsProFeatures
        ) else {
            showingFileTabLimitAlert = true
            return
        }

        let sourceTab = selectedFileTab
        let seedPath = sourceTab.flatMap { fileBrowser.lastVisitedPath(for: $0) }
            ?? selectedTab.flatMap {
                tabManager.sessionState.paneState(for: $0.focusedPaneId)?.workingDirectory
            }
        let newTab = sourceTab.flatMap {
            fileTabs.duplicateTab(
                $0,
                seedPath: seedPath,
                hasProAccess: storeManager.allowsProFeatures
            )
        } ?? fileTabs.openTab(
            for: server,
            seedPath: seedPath,
            hasProAccess: storeManager.allowsProFeatures
        )

        guard let newTab else { return }
        fileBrowser.prepareNewTab(newTab, duplicating: sourceTab)
        tabManager.sessionState.selectView(availableTabs.effectiveView(for: .files), for: server.id)
    }

    func disconnect(_ server: Server) {
        isZenModeEnabled = false
        fileBrowser.disconnect(serverId: server.id)
        fileTabs.disconnect(serverId: server.id)
        tabManager.disconnectServer(server.id)
        dismissIfContextEnded()
    }

    @ViewBuilder
    func connectingStateView(serverName: String) -> some View {
        BlockingStatusView(showsScrim: false) {
            VStack(spacing: 12) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .scaleEffect(1.1)
                Text(String(format: String(localized: "Connecting to %@..."), serverName))
                    .font(.headline)
                Text(String(localized: "Preparing server details..."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
