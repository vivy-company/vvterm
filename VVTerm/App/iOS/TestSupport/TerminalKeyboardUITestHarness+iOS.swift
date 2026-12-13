#if os(iOS) && DEBUG
import Combine
import SwiftUI
import UIKit

struct TerminalKeyboardUITestHarness: View {
    final class MetadataChurnCounter: ObservableObject {
        private(set) var value = 0

        func next() -> Int {
            guard value < Int.max else { return value }
            value += 1
            return value
        }
    }

    @StateObject var linkCoordinator = TerminalLinkCoordinator()
    @State var openedLink: URL?

    static let paneId = UUID(uuidString: "B54F29D8-7C3E-4DB8-B3D7-9D9F1604B755")!
    private static let clearTerminalBackgroundCacheForUITest: Void = {
        guard Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-clear-terminal-background-cache"
        ) else {
            return
        }
        UserDefaults.standard.removeObject(forKey: "terminalBackgroundColor")
    }()
    static let codexTUIResponse = Data(
        "\u{1B}[?1049h\u{1B}[?2004h\u{1B}[?1004h\u{1B}]0;Codex\u{07}\u{1B}[2J\u{1B}[HCodex response\r\n\u{1B}[?25h".utf8
    )
    static let mouseCaptureSequence = Data(
        "\u{1B}[?1000h\u{1B}[?1006h".utf8
    )
    static let touchSelectionFixture = Data(
        (
            (0..<40)
                .map { "VVTerm local selection fixture \($0)" }
                .joined(separator: "\r\n") + "\r\n"
        ).utf8
    )
    static let terminalResponseBurst = Data(
        String(repeating: "\u{1B}[c", count: 96).utf8
    )

    init(
        tabManager: TerminalTabManager,
        voiceInputRuntimeStore: VoiceInputRuntimeStore
    ) {
        self.tabManager = tabManager
        self.voiceInputRuntimeStore = voiceInputRuntimeStore
        _keyboardCoordinator = ObservedObject(
            wrappedValue: tabManager.keyboardCoordinator
        )
        _presentationState = ObservedObject(
            wrappedValue: tabManager.presentationState
        )
        _floatingVoiceOperation = ObservedObject(
            wrappedValue: voiceInputRuntimeStore.runtime(for: Self.paneId).recordingOperation
        )
        _floatingControlPreferences = State(
            initialValue: Self.floatingControlPreferencesForUITest()
        )
        _ = Self.clearTerminalBackgroundCacheForUITest
    }

    enum LifecycleStatus: String {
        case initial
        case connected
        case inactive
        case background
    }

    enum SimulatedKeyboardGeometry {
        case docked
        case floating
        case hidden
    }

    enum KeyboardAccessoryPairingObservation {
        case idle
        case observing(accessoryOnlyObserved: Bool)
        case completed(accessoryOnlyObserved: Bool)

        var status: String {
            switch self {
            case .idle:
                "idle"
            case .observing:
                "observing"
            case .completed:
                "completed"
            }
        }

        var observedAccessoryOnly: Bool {
            switch self {
            case .idle:
                false
            case .observing(let accessoryOnlyObserved),
                 .completed(let accessoryOnlyObserved):
                accessoryOnlyObserved
            }
        }
    }

    @EnvironmentObject var ghosttyApp: GhosttyRuntime
    @EnvironmentObject var appLockManager: AppLockManager
    let tabManager: TerminalTabManager
    let voiceInputRuntimeStore: VoiceInputRuntimeStore
    @ObservedObject var keyboardCoordinator: TerminalKeyboardCoordinator
    @ObservedObject var presentationState: TerminalPresentationStateStore
    @ObservedObject var floatingVoiceOperation: VoiceRecordingOperationCoordinator
    @AppStorage(PrivacyModeSettings.enabledKey) var privacyModeEnabled = false
    @State var terminalView: GhosttyTerminalView?
    @State var terminalReady = false
    @State var showsTerminal = true
    @State var showingSettings = false
    @State var showingViewportCover = false
    @State var simulatesPrivacyShield = false
    @State var focusRequestID = 0
    @State var keyboardVisible = false
    @State var keyboardHeight: CGFloat = 0
    @State var keyboardFrame: CGRect?
    @State var keyboardShowTransitionCount = 0
    @State var keyboardHideTransitionCount = 0
    @State var foreignKeyboardFrameInjectionCount = 0
    @State var keyboardAccessoryPairingObservation = KeyboardAccessoryPairingObservation.idle
    @State var diagnostics = "notReady"
    @State var lifecycleStatus = LifecycleStatus.initial
    @State var receivedInputHex = "none"
    @State var receivedInput = Data()
    @State var returnInputCount = 0
    @State var codexResponseCount = 0
    @State var outputBurstRequestID = 0
    @State var selectionOutputRequestID = 0
    @State var selectionOutputRows = 0
    @State var selectionRedraws = 0
    @State var completedOutputBurstCount = 0
    @State var zoomActionCount = 0
    @State var lastZoomAction = "none"
    @State var paneShortcutActionCount = 0
    @State var lastPaneShortcutAction = "none"
    @State var paneFocusActionCount = 0
    @StateObject var terminalMetadataChurn = MetadataChurnCounter()
    @State var showingPaneCloseConfirmation = false
    @State var lastPaneCloseDialogAction = "none"
    @State var floatingControlPreferences: TerminalFloatingControlPreferences
    @Environment(\.scenePhase) var scenePhase

    var preservesTerminalSize: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-preserve-terminal-size")
    }

    var simulatesKeyboardFrames: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-simulate-keyboard-frames")
    }

    var simulatesCodexTUIResponse: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-codex-tui-response")
    }

    var simulatesTerminalMouseCapture: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-terminal-mouse-capture")
    }

    var seedsTerminalSelectionFixture: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-terminal-selection-fixture")
    }

    var seedsTerminalPasteboard: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains("--vvterm-ui-test-terminal-pasteboard")
    }

    var testsAppShortcutInputs: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-terminal-app-shortcut-inputs"
        )
    }

    var simulatesTerminalMetadataChurn: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-terminal-metadata-churn"
        )
    }

    var simulatesSlowFloatingTranscription: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-floating-slow-transcription"
        )
    }

    var voicePresentation: TerminalVoicePresentationState {
        presentationState.voicePresentation(for: Self.paneId)
    }

    var floatingInputPhase: TerminalFloatingInputPhase {
        TerminalFloatingInputPhase(
            voiceOperationPhase: floatingVoiceOperation.phase,
            voicePresentation: voicePresentation
        )
    }

    var floatingControlPresentation:
        TerminalFloatingControlPresentationPolicy.Presentation {
        guard !voicePresentation.showsRecordingPanel else { return .hidden }
        return TerminalFloatingControlPresentationPolicy.presentation(
            for: TerminalFloatingControlPresentationPolicy.Facts(
                isTerminalSelected: showsTerminal,
                hasFocusedPane: terminalReady,
                keyboardIsUserHidden: keyboardCoordinator.isUserHidden,
                isSoftwareKeyboardVisible: keyboardCoordinator.isSoftwareKeyboardVisible,
                findNavigatorIsVisible: false,
                isZenModeEnabled: false,
                isFloatingControlShownInZen: true,
                preferences: floatingControlPreferences,
                hasProAccess: hasFloatingControlProAccess,
                inputPhase: floatingInputPhase
            )
        )
    }

    var hasFloatingControlProAccess: Bool {
        !Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-floating-free"
        )
    }

    var simulatesStaleLightAccessoryCacheOnResume: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(
            "--vvterm-ui-test-stale-light-accessory-cache-on-resume"
        )
    }

    let diagnosticTimer = Timer.publish(every: 0.15, on: .main, in: .common).autoconnect()
}
#endif
