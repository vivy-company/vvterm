#if os(iOS) && DEBUG
import Combine
import SwiftUI
import UIKit

struct TerminalReconnectDiagnosticsLabel: UIViewRepresentable {
    let tabManager: TerminalTabManager
    let serverId: UUID?
    let fallback: String

    func makeCoordinator() -> Coordinator {
        Coordinator(tabManager: tabManager)
    }

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.accessibilityIdentifier = "vvterm.reconnectTest.diagnostics"
        label.backgroundColor = UIColor.black.withAlphaComponent(0.8)
        label.font = .monospacedSystemFont(ofSize: 9, weight: .regular)
        label.isUserInteractionEnabled = false
        label.numberOfLines = 12
        label.textColor = .white
        context.coordinator.install(label)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        context.coordinator.update(serverId: serverId, fallback: fallback)
    }

    static func dismantleUIView(_ label: UILabel, coordinator: Coordinator) {
        coordinator.invalidate()
    }

    @MainActor
    final class Coordinator {
        private let tabManager: TerminalTabManager
        private weak var label: UILabel?
        private weak var configuredTerminal: GhosttyTerminalView?
        private var serverId: UUID?
        private var fallback = "setup=preparing"
        private var timer: Timer?
        private var keyboardHideObserver: NSObjectProtocol?
        private var keyboardHideCount = 0

        init(tabManager: TerminalTabManager) {
            self.tabManager = tabManager
        }

        func install(_ label: UILabel) {
            self.label = label
            keyboardHideObserver = NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.keyboardHideCount += 1 }
            }
            let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            refresh()
        }

        func update(serverId: UUID?, fallback: String) {
            self.serverId = serverId
            self.fallback = fallback
            refresh()
        }

        func invalidate() {
            timer?.invalidate()
            timer = nil
            if let keyboardHideObserver { NotificationCenter.default.removeObserver(keyboardHideObserver) }
            keyboardHideObserver = nil
        }

        private func refresh() {
            guard let serverId,
                  let paneId = tabManager.sessionState.selectedTab(for: serverId)?.focusedPaneId else {
                publish(fallback)
                return
            }

            let state = tabManager.sessionState.paneState(for: paneId)?.connectionState ?? .idle
            let title = tabManager.titleStore.runtimeTitles[paneId] ?? "none"
            let workingDirectory = tabManager.sessionState.paneState(for: paneId)?.workingDirectory ?? "none"
            guard let terminal = tabManager.terminalSurfaceStore.ghosttySurface(for: paneId) else {
                publish("setup=ready state=\(connectionToken(state)) title=\(title) terminal=missing")
                return
            }

            if configuredTerminal !== terminal {
                configuredTerminal?.accessibilityIdentifier = nil
                terminal.keyboardUITestSetHardwareKeyboardAttached(
                    Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-split-pane-focus")
                )
                if usesKeyboardFrameSimulation {
                    if let frame = terminalReconnectVisibleKeyboardFrame(for: terminal) {
                        tabManager.keyboardCoordinator.keyboardUITestSetSoftwareKeyboardEndFrame(frame)
                        configuredTerminal = terminal
                    }
                } else {
                    configuredTerminal = terminal
                }
            }
            if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-repeat-keyboard-updates") {
                terminal.updateHardwareKeyboardState(reloadInputViewsIfNeeded: true)
            }
            terminal.isAccessibilityElement = true
            terminal.accessibilityIdentifier = "vvterm.reconnectTest.terminalSurface"
            let keyboard = tabManager.keyboardCoordinator
            if Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-repeat-keyboard-state") {
                keyboard.objectWillChange.send()
            }
            let keyboardHeight = keyboard.softwareKeyboardEndFrame?.height ?? 0
            let shellId = tabManager.transportCoordinator.activeSSHRoute(for: paneId)?.shellId
            let terminalDiagnostics = terminal.keyboardUITestDiagnostics(
                keyboardVisible: keyboard.isSoftwareKeyboardVisible,
                keyboardHeight: keyboardHeight
            )
            let tabSurfaces = tabManager.sessionState.tabs(for: serverId).flatMap(\.allPaneIds)
                .compactMap { tabManager.terminalSurfaceStore.ghosttySurface(for: $0) }
            publish([
                "tabAttached=\(tabSurfaces.filter { $0.window != nil }.count)",
                "tabPaused=\(tabSurfaces.filter(\.isRenderingPaused).count)",
                "tabResizes=\(tabSurfaces.reduce(0) { $0 + $1.keyboardUITestGridResizeCount })",
                "keyboardHides=\(keyboardHideCount)",
                "draft=\(tabManager.richPasteRuntimeStore.runtime(for: paneId, tabManager: tabManager).composer.draft)|",
                "setup=ready",
                "state=\(connectionToken(state))",
                "title=\(title)",
                "cwd=\(workingDirectory)",
                "shell=\(shellId != nil)",
                "shellId=\(shellId?.uuidString ?? "none")",
                "focusedPaneId=\(paneId)",
                "inputAllowed=\(terminal.terminalInputAcquisitionAllowed)",
                "acceptsInput=\(terminal.acceptsTerminalInput)",
                "writeCallback=\(terminal.writeCallback != nil)",
                "presentationOwner=\(terminal.panePresentationOwner != nil)",
                terminalDiagnostics,
                "routeUpdates=\(TerminalRouteUITestRenderProbe.updateCount)",
            ].joined(separator: " "))
        }

        private func publish(_ diagnostics: String) {
            label?.text = diagnostics
            label?.accessibilityLabel = diagnostics
        }

        private var usesKeyboardFrameSimulation: Bool {
            Foundation.ProcessInfo.processInfo.arguments.contains(
                "--vvterm-ui-test-simulate-keyboard-frames"
            )
        }

        private func connectionToken(_ state: ConnectionState) -> String {
            switch state {
            case .disconnected:
                "disconnected"
            case .connecting:
                "connecting"
            case .connected:
                "connected"
            case .reconnecting(let attempt):
                "reconnecting\(attempt)"
            case .failed:
                "failed"
            case .idle:
                "idle"
            }
        }
    }
}

func terminalReconnectVisibleKeyboardFrame(for terminal: UIView) -> CGRect? {
    // Keyboard notifications use screen coordinates, while an iPad app window
    // can occupy only part of the display. Keep the simulated frame within the
    // terminal's actual window and convert it to the notification coordinate
    // space before forwarding it to the production coordinator.
    guard let window = terminal.window else { return nil }
    let bounds = window.screen.coordinateSpace.convert(window.bounds, from: window)
    let height = min(CGFloat(400), bounds.height)
    return CGRect(
        x: bounds.minX,
        y: bounds.maxY - height,
        width: bounds.width,
        height: height
    )
}
#endif
