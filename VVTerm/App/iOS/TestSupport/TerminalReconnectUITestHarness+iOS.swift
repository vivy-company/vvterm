#if os(iOS) && DEBUG
import Combine
import SwiftUI
import UIKit

/// Boots the production server route against a loopback SSH fixture. Only the
/// app's root data is seeded here; terminal, reconnect, responder, and SSH work
/// all run through the same types used by the normal iOS route.
struct TerminalReconnectUITestHarness: View {
    enum FixtureState {
        case preparing
        case ready(Server)
        case failed(String)
    }

    enum FixtureError: LocalizedError {
        case missingUsername
        case invalidPrivateKey
        case missingETConfiguration

        var errorDescription: String? {
            switch self {
            case .missingUsername:
                "Missing loopback SSH username"
            case .invalidPrivateKey:
                "Invalid loopback SSH private key"
            case .missingETConfiguration:
                "Missing loopback ET port or startup command"
            }
        }
    }

    static let serverId = UUID(uuidString: "D3A03FD5-453E-43AC-8BB5-838E5D5D1990")!
    static let workspaceId = UUID(uuidString: "B51203C0-15B5-47E3-9322-D4D7E8A51990")!
    static let sshHost = "127.0.0.1"
    static let sshPort = 22_229
    static let fixtureDefaults = UserDefaults(suiteName: "app.vivy.vvterm.dev199-ui-test")!
    static let fixturePrivateKeyDefaultsKey = "sshPrivateKeyBase64"
    static let fixtureUsernameDefaultsKey = "sshUsername"

    let tabManager: TerminalTabManager
    @ObservedObject var serverManager: ServerManager
    private let serverWakeCoordinator: ServerWakeCoordinator
    @ObservedObject private var engagementTracker: EngagementTracker
    private let statsDependencies: ServerStatsScreenDependencies
    private let terminalSecurityActions: TerminalSecurityActions
    private let serverFormDependencies: ServerFormDependencies
    private let voiceModelManagers: VoiceSettingsModelManagerOwner
    private let voiceInputRuntimeStore: VoiceInputRuntimeStore
    private let hostedEnvironment: iOSHostedEnvironment
    private let makeLocalDiscoveryManager: LocalSSHDiscoveryManagerFactory
    @StateObject var fileTabs: RemoteFileTabManager
    @ObservedObject private var fileBrowser: RemoteFileBrowserStore
    @State var fixtureState = FixtureState.preparing
    @EnvironmentObject var viewTabConfiguration: ViewTabConfigurationManager

    init(
        tabManager: TerminalTabManager,
        serverManager: ServerManager,
        serverWakeCoordinator: ServerWakeCoordinator,
        fileBrowser: RemoteFileBrowserStore,
        engagementTracker: EngagementTracker,
        statsDependencies: ServerStatsScreenDependencies,
        terminalSecurityActions: TerminalSecurityActions,
        serverFormDependencies: ServerFormDependencies,
        voiceModelManagers: VoiceSettingsModelManagerOwner,
        voiceInputRuntimeStore: VoiceInputRuntimeStore,
        hostedEnvironment: iOSHostedEnvironment,
        makeLocalDiscoveryManager: @escaping LocalSSHDiscoveryManagerFactory
    ) {
        self.tabManager = tabManager
        _serverManager = ObservedObject(wrappedValue: serverManager)
        self.serverWakeCoordinator = serverWakeCoordinator
        _fileBrowser = ObservedObject(wrappedValue: fileBrowser)
        _engagementTracker = ObservedObject(wrappedValue: engagementTracker)
        self.statsDependencies = statsDependencies
        self.terminalSecurityActions = terminalSecurityActions
        self.serverFormDependencies = serverFormDependencies
        self.voiceModelManagers = voiceModelManagers
        self.voiceInputRuntimeStore = voiceInputRuntimeStore
        self.hostedEnvironment = hostedEnvironment
        self.makeLocalDiscoveryManager = makeLocalDiscoveryManager
        _fileTabs = StateObject(
            wrappedValue: RemoteFileTabManager(defaults: Self.fixtureDefaults)
        )
    }

    var body: some View {
        fixtureContent
            .overlay(alignment: .topLeading) {
                TerminalReconnectDiagnosticsLabel(
                    tabManager: tabManager,
                    serverId: activeServer?.id,
                    fallback: fixtureDiagnosticFallback
                )
                    // Keep diagnostics from covering the controls under test.
                    .frame(height: 12)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .trailing) {
                if usesTabSwitchHarness && !usesSessionsHarness, let server = activeServer {
                    VStack {
                        ForEach(Array(tabManager.sessionState.tabs(for: server.id).enumerated()), id: \.element.id) { index, tab in
                            Button("Tab \(index)") { tabManager.sessionState.selectTab(tab.id, for: server.id) }
                                .accessibilityIdentifier("vvterm.tabSwitch.\(index)")
                        }
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if exposesKeyboardLossControl {
                    HStack(spacing: 6) {
                        Button("Lose Input") {
                            beginUnexpectedKeyboardLoss()
                        }
                        .accessibilityIdentifier("vvterm.reconnectTest.keyboard.unexpectedLoss")

                        if simulatesKeyboardFrames {
                            Button("Stale Find Frame") {
                                simulateVisibleFindKeyboardFrame()
                            }
                            .accessibilityIdentifier("vvterm.reconnectTest.keyboard.staleFindFrame")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .padding(.top, 140)
                    .padding(.leading, 8)
                }
            }
            .overlay(alignment: .topTrailing) {
                if usesNavigationHarness, activeServer != nil {
                    Button("Toggle Servers") {
                        toggleServerMetadata()
                    }
                    .accessibilityIdentifier(
                        "vvterm.navigationTest.toggleServerMetadata"
                    )
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .padding(.top, 140)
                    .padding(.trailing, 8)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if usesSplitPaneFocusHarness, let server = activeServer {
                    Button("Create Split") {
                        guard let tab = tabManager.sessionState.selectedTab(for: server.id) else { return }
                        _ = tabManager.performSplitCommand(.splitDown, in: tab, hasProAccess: true)
                    }
                    .accessibilityIdentifier("vvterm.splitFocusTest.create")
                    .buttonStyle(.borderedProminent)
                    .padding(6)
                }
                if usesETRecoveryHarness, let server = activeServer {
                    HStack {
                        Button("Reconnect") {
                            guard let paneId = tabManager.sessionState.selectedTab(for: server.id)?.focusedPaneId else { return }
                            _ = tabManager.reconnectCoordinator.request(for: paneId, requiresReadyNetwork: false)
                        }
                        .accessibilityIdentifier("vvterm.etRecoveryTest.reconnect")
                        Button("Send Input") {
                            guard let paneId = tabManager.sessionState.selectedTab(for: server.id)?.focusedPaneId else { return }
                            tabManager.transportCoordinator.sendEternalTerminalInput(Data("x".utf8), for: paneId)
                        }
                        .accessibilityIdentifier("vvterm.etRecoveryTest.input")
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(6)
                }
                if usesColdRelaunchHarness {
                    Text(coldRelaunchDiagnostics)
                        .font(.caption2.monospaced())
                        .accessibilityIdentifier("vvterm.coldRelaunchTest.diagnostics")
                        .padding(6)
                }
            }
            .task {
                await prepareFixture()
            }
    }

    @ViewBuilder
    private var fixtureContent: some View {
        switch fixtureState {
        case .preparing:
            ProgressView()
        case .ready(let server):
            if usesNavigationHarness {
                iOSContentView(
                    serverManager: serverManager,
                    serverWakeCoordinator: serverWakeCoordinator,
                    engagementTracker: engagementTracker,
                    tabManager: tabManager,
                    fileTabs: fileTabs,
                    fileBrowser: fileBrowser,
                    statsDependencies: statsDependencies,
                    terminalSecurityActions: terminalSecurityActions,
                    serverFormDependencies: serverFormDependencies,
                    voiceModelManagers: voiceModelManagers,
                    voiceInputRuntimeStore: voiceInputRuntimeStore,
                    hostedEnvironment: hostedEnvironment,
                    makeLocalDiscoveryManager: makeLocalDiscoveryManager
                )
            } else {
                NavigationStack {
                    ServerTerminalRoute(
                        tabManager: tabManager,
                        serverManager: serverManager,
                        fileTabs: fileTabs,
                        fileBrowser: fileBrowser,
                        statsDependencies: statsDependencies,
                        terminalSecurityActions: terminalSecurityActions,
                        serverFormDependencies: serverFormDependencies,
                        voiceModelManagers: voiceModelManagers,
                        voiceInputRuntimeStore: voiceInputRuntimeStore,
                        route: .active(serverId: server.id),
                        makeLocalDiscoveryManager: makeLocalDiscoveryManager,
                        onBack: {}
                    )
                }
            }
        case .failed(let message):
            Text(message)
        }
    }

    var activeServer: Server? {
        guard case .ready(let server) = fixtureState else { return nil }
        return server
    }

    var usesSessionsHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-sessions")
    }

    var usesETRecoveryHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-et-recovery")
    }

    var usesTabSwitchHarness: Bool {
        usesSessionsHarness || Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-tab-switch")
    }

    private var usesSplitPaneFocusHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-split-pane-focus")
    }

    private var exposesKeyboardLossControl: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-unexpected-keyboard-loss-control"
        )
    }

    private var simulatesKeyboardFrames: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-simulate-keyboard-frames"
        )
    }

    var usesNavigationHarness: Bool {
        usesSessionsHarness || Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-server-navigation"
        )
    }

    var startsWithUnopenedServer: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-fresh-server-navigation"
        )
    }

    var usesColdRelaunchHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-cold-relaunch"
        )
    }

    var seedsColdRelaunchHarness: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-seed-cold-relaunch"
        )
    }

    private var coldRelaunchDiagnostics: String {
        guard let serverId = activeServer?.id else { return "setup=preparing" }
        let tabs = tabManager.sessionState.tabs(for: serverId)
        let paneCount = tabs.reduce(0) { $0 + $1.paneCount }
        let selected = tabManager.sessionState.selectedTabId(for: serverId)?.uuidString ?? "none"
        let focused = tabManager.sessionState.selectedTab(for: serverId)?.focusedPaneId.uuidString ?? "none"
        let disconnected = tabs.flatMap(\.allPaneIds).filter {
            tabManager.sessionState.paneState(for: $0)?.connectionState == .disconnected
        }.count
        return "setup=ready tabs=\(tabs.count) panes=\(paneCount) selected=\(selected) focused=\(focused) disconnected=\(disconnected)"
    }

    private var focusedTerminal: GhosttyTerminalView? {
        guard let serverId = activeServer?.id,
              let paneId = tabManager.sessionState.selectedTab(for: serverId)?.focusedPaneId else {
            return nil
        }
        return tabManager.terminalSurfaceStore.ghosttySurface(for: paneId)
    }

    private func beginUnexpectedKeyboardLoss() {
        focusedTerminal?.keyboardUITestBeginUnexpectedSoftwareKeyboardLoss()
        if simulatesKeyboardFrames {
            tabManager.keyboardCoordinator.keyboardUITestSetSoftwareKeyboardEndFrame(nil)
        }
    }

    private func simulateVisibleFindKeyboardFrame() {
        guard simulatesKeyboardFrames,
              let focusedTerminal,
              let frame = terminalReconnectVisibleKeyboardFrame(for: focusedTerminal) else {
            return
        }
        tabManager.keyboardCoordinator.keyboardUITestSetSoftwareKeyboardEndFrame(
            frame
        )
    }

    private func toggleServerMetadata() {
        guard let activeServer else { return }
        let servers = serverManager.stateStore.servers.isEmpty
            ? navigationFixtureServers(activeServer: activeServer)
            : []
        serverManager.stateStore.replaceCollections(
            servers: servers,
            workspaces: serverManager.stateStore.workspaces
        )
    }

    private var fixtureDiagnosticFallback: String {
        switch fixtureState {
        case .preparing:
            "setup=preparing"
        case .ready:
            "setup=ready pane=missing"
        case .failed(let error):
            "setup=failed error=\(error)"
        }
    }
}
#endif
