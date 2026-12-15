#if os(iOS) && DEBUG
import Combine
import SwiftUI
import UIKit

extension TerminalKeyboardUITestHarness {
    func configureLifecycleHarness() async {
        guard let terminalView else { return }
        let manager = tabManager
        if manager.sessionState.paneState(for: Self.paneId) == nil {
            let tab = TerminalTab(serverId: UUID(), title: "Keyboard lifecycle test")
            manager.sessionState.setPaneState(TerminalPaneState(
                paneId: Self.paneId,
                tabId: tab.id,
                serverId: tab.serverId
            ))
        }
        manager.registerTerminalSurface(terminalView, for: Self.paneId)
        manager.updatePaneState(Self.paneId, connectionState: .connected)
        manager.keyboardCoordinator.setActivePane(Self.paneId)
        manager.keyboardCoordinator.setViewActive(true)
        if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-terminal-scroll-history") {
            let history = (0..<200).map { "VVTerm scroll row \($0)" }.joined(separator: "\r\n") + "\r\n"
            _ = await terminalView.receiveTerminalOutput(Data(history.utf8))
            manager.keyboardCoordinator.userRequestedHide()
        }
        if seedsTerminalSelectionFixture || simulatesTerminalMouseCapture {
            _ = await terminalView.receiveTerminalOutput(Self.touchSelectionFixture)
        }
        if simulatesTerminalMouseCapture {
            _ = await terminalView.receiveTerminalOutput(Self.mouseCaptureSequence)
            if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-terminal-mouse-motion") {
                _ = await terminalView.receiveTerminalOutput(Data("\u{1B}[?1003h".utf8))
            }
        }
        terminalView.onOpenLink = linkCoordinator.request
        if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-terminal-link-fixture") {
            let fixture = "\u{1B}[2J\u{1B}[25;1Hhttps://example.com/visible\r\n\u{1B}]8;;https://example.com/actual\u{07}Hidden target\u{1B}]8;;\u{07}\r\n\u{1B}]8;;file://remote/tmp/example.txt\u{07}Remote file\u{1B}]8;;\u{07}\r\n"
            _ = await terminalView.receiveTerminalOutput(Data(fixture.utf8))
        }
        if seedsTerminalPasteboard {
            UIPasteboard.general.string = "touch-paste"
        }
        lifecycleStatus = .connected
    }

    func requestSoftwareKeyboard() {
        keyboardAccessoryPairingObservation = .observing(
            accessoryOnlyObserved: false
        )
        tabManager.keyboardCoordinator.userRequestedShow()
        terminalView?.dismissFindNavigator()
    }

    func presentSettings() {
        tabManager.keyboardCoordinator
            .deactivateInputImmediately(reason: .routeModal)
        showingSettings = true
    }

    func requestPaneCloseConfirmation() {
        tabManager.keyboardCoordinator
            .deactivateInputImmediately(reason: .routeModal)
        showingPaneCloseConfirmation = true
    }

    func showFindInput() {
        terminalView?.showFindNavigator()
    }

    func applyRouteActivation(
        _ sceneActivation: TerminalKeyboardRouteActivationPolicy.SceneActivation,
        windowOwnership: TerminalKeyboardRouteActivationPolicy.WindowOwnership = .unknown,
        contentObscured: Bool = false
    ) {
        let manager = tabManager
        let presentationOwnership: TerminalKeyboardRouteActivationPolicy.PresentationOwnership =
            showingSettings || showingPaneCloseConfirmation ? .routeModal : .terminal
        switch TerminalKeyboardRouteActivationPolicy.effect(
            routeVisible: true,
            terminalSelected: showsTerminal,
            sceneActivation: sceneActivation,
            windowOwnership: windowOwnership,
            presentationOwnership: presentationOwnership,
            contentObscured: contentObscured
        ) {
        case .activate:
            activateTerminalInput()
        case .suspend:
            manager.keyboardCoordinator.activeTerminalSceneWillDeactivate(for: Self.paneId)
        case .deactivate:
            if contentObscured {
                manager.keyboardCoordinator.deactivateInputImmediately()
            } else if presentationOwnership == .routeModal {
                manager.keyboardCoordinator.deactivateInputImmediately(reason: .routeModal)
            } else {
                manager.keyboardCoordinator.setViewActive(false)
                manager.keyboardCoordinator.setActivePane(nil)
            }
        }
    }

    func applySimulatedKeyboardGeometry(_ geometry: SimulatedKeyboardGeometry, additionalHeight: CGFloat = 0) {
        guard let screenBounds = terminalView?.window?.screen.bounds else { return }
        let frame: CGRect?
        switch geometry {
        case .docked:
            // Leave room for the docked iPad keyboard in geometry-driven tests.
            let height = min(screenBounds.width >= 768 ? 480 : 360, screenBounds.height * 0.46) + additionalHeight
            frame = CGRect(
                x: screenBounds.minX,
                y: screenBounds.maxY - height,
                width: screenBounds.width,
                height: height
            )
        case .floating:
            let width = min(320, screenBounds.width * 0.45)
            let height = min(260, screenBounds.height * 0.3)
            frame = CGRect(
                x: screenBounds.midX - width / 2,
                y: screenBounds.maxY - height - 100,
                width: width,
                height: height
            )
        case .hidden:
            frame = nil
        }

        let visible = frame != nil
        if visible != keyboardVisible {
            if visible {
                keyboardShowTransitionCount += 1
            } else {
                keyboardHideTransitionCount += 1
            }
        }
        keyboardVisible = visible
        keyboardHeight = frame?.height ?? 0
        keyboardFrame = frame
        if let frame {
            tabManager.keyboardCoordinator
                .keyboardUITestSetSoftwareKeyboardEndFrame(frame)
        } else {
            tabManager.keyboardCoordinator
                .keyboardUITestReceiveSoftwareKeyboardHidden()
        }
        refreshDiagnostics()
    }

    func simulateSameScreenForeignKeyboardFrame() {
        guard let screenBounds = terminalView?.window?.screen.bounds else { return }
        let height = min(360, screenBounds.height * 0.38)
        let frame = CGRect(
            x: screenBounds.minX,
            y: screenBounds.maxY - height,
            width: screenBounds.width,
            height: height
        )
        tabManager.keyboardCoordinator
            .keyboardUITestReceiveKeyboardEndFrame(frame, isLocal: false)
        foreignKeyboardFrameInjectionCount += 1
        refreshDiagnostics()
    }

    func handleSceneWillDeactivate(_ notification: Notification) {
        if let notifyingScene = notification.object as? UIScene,
           let terminalScene = terminalView?.window?.windowScene,
           notifyingScene !== terminalScene {
            return
        }

        terminalView?.pauseRendering(
            preservingForegroundKeyboardGrid: keyboardCoordinator.softwareKeyboardEndFrame != nil
        )

        if AppContentProtectionPolicy.shouldPrepareForSceneDeactivation(
            fullAppLockEnabled: appLockManager.fullAppLockEnabled,
            privacyModeEnabled: privacyModeEnabled,
            isAppLocked: appLockManager.isAppLocked
        ) {
            tabManager.keyboardCoordinator.deactivateInputImmediately()
        } else {
            applyRouteActivation(.foregroundInactive)
        }
    }

    func resumeLifecycleHarnessAfterForeground() {
        guard terminalReady else { return }
        terminalView?.resumeRendering()
        activateTerminalInput()
        lifecycleStatus = .connected
    }

    private func activateTerminalInput() {
        tabManager.keyboardCoordinator.setActivePane(Self.paneId)
        tabManager.keyboardCoordinator.setViewActive(true)
        tabManager.keyboardCoordinator.activeTerminalSceneDidActivate(for: Self.paneId)
        // Suspension clears the observed frame. The coordinator accepts the
        // simulated replacement only after the scene becomes active.
        if simulatesKeyboardFrames {
            tabManager.keyboardCoordinator
                .keyboardUITestSetSoftwareKeyboardEndFrame(keyboardFrame)
        }
    }

    func keyboardAvoidanceDiagnostics(for terminal: GhosttyTerminalView) -> String {
        guard let window = terminal.window else {
            return "preserveSize=\(preservesTerminalSize) terminalTop=unavailable terminalBottom=unavailable cursorBottom=unavailable keyboardTop=unavailable"
        }

        let terminalFrame = terminal.convert(terminal.bounds, to: window)
        let terminalScreenFrame = window.convert(terminalFrame, to: window.screen.coordinateSpace)
        let visibleTerminalFrame = terminalFrame.intersection(window.bounds)
        let cursorFrame = terminal.convert(terminal.keyboardAvoidanceCursorRect(), to: window)
        let keyboardTop = keyboardFrame.map {
            window.convert($0, from: window.screen.coordinateSpace).minY
        }
        return [
            "preserveSize=\(preservesTerminalSize)",
            "terminalTop=\(metricText(terminalFrame.minY))",
            "terminalLeft=\(metricText(terminalFrame.minX))",
            "terminalWidth=\(metricText(terminalFrame.width))",
            "terminalScreenLeft=\(metricText(terminalScreenFrame.minX))",
            "terminalScreenTop=\(metricText(terminalScreenFrame.minY))",
            "terminalScreenWidth=\(metricText(terminalScreenFrame.width))",
            "terminalScreenHeight=\(metricText(terminalScreenFrame.height))",
            "terminalBottom=\(metricText(terminalFrame.maxY))",
            "terminalHeight=\(metricText(terminalFrame.height))",
            "visibleTerminalHeight=\(metricText(visibleTerminalFrame.isNull ? 0 : visibleTerminalFrame.height))",
            "cursorBottom=\(metricText(cursorFrame.maxY))",
            "keyboardTop=\(keyboardTop.map(metricText) ?? "none")"
        ].joined(separator: " ")
    }

    var keyboardPresentationDescription: String {
        switch keyboardCoordinator.softwareKeyboardPresentation {
        case .hidden:
            return "hidden"
        case .docked:
            return "docked"
        case .floating:
            return "floating"
        }
    }

    func metricText(_ value: CGFloat) -> String {
        String(format: "%.1f", Double(value))
    }
}
#endif
