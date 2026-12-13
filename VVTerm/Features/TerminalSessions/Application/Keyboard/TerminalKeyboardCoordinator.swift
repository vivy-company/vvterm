import CoreGraphics
import Foundation

struct TerminalKeyboardSyncScheduler: Equatable {
    enum Phase: Equatable {
        case idle(lastReason: String)
        case scheduled(reason: String)
        case syncing(reason: String, pendingReason: String?)
    }

    private(set) var phase = Phase.idle(lastReason: "initial")

    var reason: String {
        switch phase {
        case .idle(let reason), .scheduled(let reason):
            reason
        case .syncing(let reason, let pendingReason):
            pendingReason ?? reason
        }
    }

    mutating func request(reason: String) -> Bool {
        switch phase {
        case .idle:
            phase = .scheduled(reason: reason)
            return true
        case .scheduled:
            phase = .scheduled(reason: reason)
            return false
        case .syncing(let activeReason, _):
            phase = .syncing(reason: activeReason, pendingReason: reason)
            return false
        }
    }

    mutating func beginSync() -> String? {
        guard case .scheduled(let reason) = phase else { return nil }
        phase = .syncing(reason: reason, pendingReason: nil)
        return reason
    }

    mutating func finishSync() -> Bool {
        guard case .syncing(let reason, let pendingReason) = phase else { return false }
        if pendingReason != nil {
            phase = .scheduled(reason: "coalescedResync")
            return true
        }
        phase = .idle(lastReason: reason)
        return false
    }

    mutating func cancel(reason: String) {
        phase = .idle(lastReason: reason)
    }
}

#if os(iOS)
import Combine
import os.log

@MainActor
protocol TerminalKeyboardInputSession: AnyObject {
    func keyboardCoordinatorDiagnosticSnapshot() -> TerminalKeyboardCoordinatorDiagnosticSnapshot
    @discardableResult
    func acquireTerminalInput() -> Bool
    @discardableResult
    func forceSoftwareKeyboardInput() -> Bool
    @discardableResult
    func focusTerminalInputWithoutShowingSoftwareKeyboard() -> Bool
    func setSoftwareKeyboardHidden(_ hidden: Bool)
    func setTerminalInputAcquisitionAllowed(_ allowed: Bool)
    func releaseTerminalInput()
    func releaseTerminalInputForReacquisition(completion: @escaping () -> Void)
    func setTerminalInputAccessorySuppressed(_ suppressed: Bool)
    func refreshTerminalInputAccessoryAppearance()
}

/// Owns the terminal text-input session and observes what UIKit actually
/// does with it. The design rule that keeps this correct: the app CONTROLS
/// only the session (first responder) from app state; whether a software
/// keyboard is on screen is OBSERVED from keyboard frame notifications and
/// never predicted. Hardware attachment only excludes native-dismissal
/// inference; iOS decides whether to present the software keyboard for an active
/// session (it knows about attached keyboards and iPhone Mirroring
/// authoritatively). When UIKit accepts the responder but reports no real
/// software-keyboard frame, the terminal hides its input accessory so the
/// user never gets a long-lived bar without a keyboard.
@MainActor
final class TerminalKeyboardCoordinator: ObservableObject {
    /// UIKit responder ownership is separate from durable typing intent. Every
    /// transition creates a new generation so delayed verification or rebuild
    /// work can never revive a responder session that another app now owns.
    enum InputOwnership: Equatable {
        case available(generation: UUID)
        case local(generation: UUID)
        case external(generation: UUID)

        var generation: UUID {
            switch self {
            case .available(let generation),
                 .local(let generation),
                 .external(let generation):
                generation
            }
        }

        var allowsLocalAcquisition: Bool {
            if case .external = self {
                return false
            }
            return true
        }
    }

    enum PresentationVerificationLayoutSource: Equatable {
        case currentLayoutFrame
        case observedEventsOnly
        case observedDismissal(hardwareKeyboardWasAttached: Bool)

        var reconcilesLayoutFrameAtDeadline: Bool {
            self == .currentLayoutFrame
        }
    }

    enum ImmediateDeactivationReason: String {
        case contentProtection
        case routeModal
    }

    nonisolated enum PresentationRefreshAction: Equatable, Sendable {
        case none
        case deferUntilVerification
        case rebuild
    }

    nonisolated enum SoftwareKeyboardPresentation: Equatable {
        case hidden
        case docked(frame: CGRect)
        case floating(frame: CGRect)

        var frame: CGRect? {
            switch self {
            case .hidden:
                nil
            case .docked(let frame), .floating(let frame):
                frame
            }
        }

        var isVisible: Bool {
            frame != nil
        }
    }

    enum PresentationRequest: Equatable {
        case none
        case automaticRefresh
        case deactivationRecovery
        case forceSoftwareKeyboard(repairActiveSession: Bool)

        var isExplicitSoftwareKeyboardRequest: Bool {
            if case .forceSoftwareKeyboard = self {
                return true
            }
            return false
        }

        var waitsForWindowOwnership: Bool {
            switch self {
            case .deactivationRecovery, .forceSoftwareKeyboard:
                return true
            case .none, .automaticRefresh:
                return false
            }
        }
    }

    enum InputDeactivationRecoveryState: Equatable {
        case idle
        case pending(paneId: UUID)
        case recovering(paneId: UUID)

        func isPending(for paneId: UUID) -> Bool {
            self == .pending(paneId: paneId)
        }
    }

    enum FindNavigatorState: Equatable {
        case inactive
        case active(terminalKeyboardWasMissing: Bool)
        /// Find can disappear while its last keyboard frame remains visible.
        /// Keep the pre-Find failure scoped to this terminal until the user's
        /// Keyboard command performs one real responder-session rebuild.
        case terminalRepairPending

        var isActive: Bool {
            if case .active = self {
                return true
            }
            return false
        }

        var requiresTerminalRepair: Bool {
            switch self {
            case .active(terminalKeyboardWasMissing: true), .terminalRepairPending:
                return true
            case .inactive, .active(terminalKeyboardWasMissing: false):
                return false
            }
        }
    }

    struct ExplicitPresentationRecovery: Equatable {
        enum Phase: Equatable {
            case rebuilding
            case waitingForActivation
        }

        let paneId: UUID
        let terminalIdentifier: ObjectIdentifier
        var phase: Phase
    }

    struct StateInputs: Equatable {
        var viewActive: Bool
        var activePaneInputEligible: Bool
        var activePaneWindowAttached: Bool
        var allowsLocalInputOwnership: Bool
        var userHidKeyboard: Bool
        var findNavigatorActive: Bool
        var inputMode: TerminalInputMode = .direct
    }

    enum KeyboardVisibilityIntent {
        case automatic
        case userHidden
        case observedHidden
    }

    @Published var keyboardVisibilityIntent = KeyboardVisibilityIntent.automatic
    var isUserHidden: Bool { keyboardVisibilityIntent != .automatic }
    /// One source of truth for software-keyboard visibility and geometry.
    /// Layout consumers convert the associated screen-space frame into their
    /// own window before using it.
    @Published var softwareKeyboardPresentation = SoftwareKeyboardPresentation.hidden
    var isSoftwareKeyboardVisible: Bool {
        softwareKeyboardPresentation.isVisible
    }
    var softwareKeyboardEndFrame: CGRect? {
        softwareKeyboardPresentation.frame
    }
    var keyboardAnimationDuration: TimeInterval = 0.25
    var keyboardAnimationCurve = TerminalKeyboardAnimationCurve.easeInOut

    var inputModeProvider: ((UUID) -> TerminalInputMode)?

    var terminalProvider: ((UUID) -> (any TerminalKeyboardInputSession)?)?

    struct ComposerInput {
        weak var session: (any TerminalComposerInputSession)?
    }
    var composerInputs: [UUID: ComposerInput] = [:]

    var activePaneId: UUID?
    var viewActive = false
    var paneInputEligibleById: [UUID: Bool] = [:]
    var paneWindowAttachedById: [UUID: Bool] = [:]
    var findNavigatorState = FindNavigatorState.inactive
    var syncScheduler = TerminalKeyboardSyncScheduler()
    var lastManagedPaneId: UUID?
    var pendingPresentationRequest = PresentationRequest.none
    var inputDeactivationRecoveryState = InputDeactivationRecoveryState.idle
    var explicitPresentationRecovery: ExplicitPresentationRecovery?
    var presentationVerifyTask: Task<Void, Never>?
    @Published var activeTerminalSceneIsForeground = true
    var inputOwnership = InputOwnership.available(generation: UUID())
    // Only a native visible-frame event establishes dismissal history.
    // A layout guide can retain geometry from an earlier input session.
    var hardwareKeyboardAttachedWhenShown: Bool?
    /// Rebuilding a session UIKit refuses to present cannot succeed by
    /// repetition; cap attempts until a keyboard actually shows (which
    /// resets the count).
    var presentationRefreshAttemptCount = 0
    let presentationRefreshAttemptLimit = 2
    /// An input assistant/shortcuts bar alone reports a small keyboard frame
    /// (~44-72pt); a real software keyboard is far taller on every device.
    let softwareKeyboardMinimumHeight: CGFloat = 100
    private let keyboardEventSource: any TerminalKeyboardEventSource
    let lifecycleLoggingEnabled: Bool

    init(
        keyboardEventSource: any TerminalKeyboardEventSource,
        lifecycleLoggingEnabled: Bool
    ) {
        self.keyboardEventSource = keyboardEventSource
        self.lifecycleLoggingEnabled = lifecycleLoggingEnabled
        keyboardEventSource.start { [weak self] event in
            self?.receive(event)
        }
    }

    isolated deinit {
        keyboardEventSource.stop()
    }

    private func receive(_ event: TerminalKeyboardEvent) {
        if let diagnostics = event.diagnostics {
            logKeyboardNotification(
                name: diagnostics.name,
                object: diagnostics.object,
                beginFrame: diagnostics.beginFrame,
                endFrame: diagnostics.endFrame,
                isLocal: event.isLocal,
                duration: event.animationDuration,
                curveRawValue: event.animationCurve?.rawValue
            )
        }

        switch event.kind {
        case .frameChanged(let frame):
            noteKeyboardEndFrame(
                frame,
                isLocal: event.isLocal,
                sourceScreenIdentifier: event.sourceScreenIdentifier,
                animationDuration: event.animationDuration,
                animationCurve: event.animationCurve
            )
        case .hidden:
            noteSoftwareKeyboardHidden(
                isLocal: event.isLocal,
                sourceScreenIdentifier: event.sourceScreenIdentifier,
                animationDuration: event.animationDuration,
                animationCurve: event.animationCurve
            )
        }
    }

    let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "app.vivy.VivyTerm",
        category: "KeyboardCoordinator"
    )
}
#endif
