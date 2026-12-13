import SwiftUI

extension ServerTransportSelection {
    var displayName: String {
        switch self {
        case .standard:
            return String(localized: "SSH")
        case .tailscale:
            return String(localized: "Tailscale")
        case .rex: return "Rex"
        case .mosh:
            return String(localized: "Mosh")
        case .eternalTerminal:
            return String(localized: "Eternal Terminal")
        case .cloudflare:
            return String(localized: "Cloudflare")
        }
    }

    var icon: String {
        switch self {
        case .standard:
            return "terminal"
        case .tailscale:
            return "network"
        case .rex: return "RemoteSessionBackend-rex"
        case .mosh:
            return "antenna.radiowaves.left.and.right"
        case .eternalTerminal:
            return "arrow.trianglehead.2.clockwise.rotate.90"
        case .cloudflare:
            return "shield.lefthalf.filled"
        }
    }

}

// MARK: - Server Form Sheet

struct ServerFormSheet: View {
    let serverManager: ServerManager
    @ObservedObject var stateStore: ServerStateStore
    @EnvironmentObject var storeManager: StoreManager
    @EnvironmentObject var appLockManager: AppLockManager
    let workspace: Workspace?
    let intent: ServerFormIntent
    let makeLocalDiscoveryManager: LocalSSHDiscoveryManagerFactory
    let onSave: (Server) -> Void

    @Environment(\.dismiss) var dismiss

    @State var form: ServerFormModel
    @StateObject var operations: ServerFormOperationController
    @State var showCloudflareOverrides: Bool = false

    @State var showingServerLimitAlert = false
    @State var showingCreateWorkspace = false
    @State var showingAddKeySheet = false
    @State var programmaticSSHKeyValue: String?
    @State var localDiscoveryPresentation: LocalDeviceDiscoveryPresentation?
    @State var hasAuthorizedSourceAccess: Bool

    let now: @Sendable () -> Date
    let makeID: @Sendable () -> UUID
    let remoteSessionBackends: [RemoteSessionBackendMetadata]

    var isEditing: Bool { intent.isEditing }

    var sourceServer: Server? { intent.sourceServer }

    var hostKeyTrustRequest: ServerSecurityApprovalRequest? {
        operations.hostKeyChallenge.map(ServerSecurityApprovalRequest.hostKey)
    }

    init(
        serverManager: ServerManager,
        workspace: Workspace?,
        intent: ServerFormIntent,
        dependencies: ServerFormDependencies,
        makeLocalDiscoveryManager: @escaping LocalSSHDiscoveryManagerFactory,
        onSave: @escaping (Server) -> Void
    ) {
        self.serverManager = serverManager
        _stateStore = ObservedObject(wrappedValue: serverManager.stateStore)
        self.workspace = workspace
        self.intent = intent
        self.makeLocalDiscoveryManager = makeLocalDiscoveryManager
        self.now = dependencies.now
        self.makeID = dependencies.makeID
        remoteSessionBackends = dependencies.remoteSessionBackends
        let saveUseCase = ServerSaveUseCase(mutations: serverManager)
        self.onSave = onSave
        _operations = StateObject(
            wrappedValue: ServerFormOperationController(
                credentialLoader: ServerFormCredentialLoader(
                    repository: dependencies.credentials
                ),
                connectionTester: dependencies.connectionTester,
                wakeOnLANMACAddressResolver: dependencies.wakeOnLANMACAddressResolver,
                hostKeys: dependencies.hostKeys,
                saveUseCase: saveUseCase,
                now: dependencies.now,
                makeID: dependencies.makeID
            )
        )

        var initialForm = ServerFormModel(
            server: intent.sourceServer,
            workspaceID: workspace?.id,
            defaultRemoteSessionEnabled: dependencies.defaultRemoteSessionEnabled(),
            defaultRemoteSessionBackendIdentifier:
                dependencies.defaultRemoteSessionBackendIdentifier(),
            defaultRemoteSessionStartupBehavior: dependencies.defaultRemoteSessionStartupBehavior()
        )
        if let prefill = intent.prefill {
            initialForm.applyPrefill(
                name: prefill.name,
                host: prefill.host,
                port: prefill.port,
                username: prefill.username
            )
        }
        if case .duplicate(let source) = intent {
            let baseName = String(
                format: String(localized: "%@ Copy"),
                source.name
            )
            initialForm.name = ServerDuplicateNamePolicy.uniqueName(
                baseName: baseName,
                existingNames: serverManager.servers.map(\.name)
            )
        }
        if !intent.isEditing {
            initialForm.autoWakeOnLANEnabled = false
        }
        _form = State(initialValue: initialForm)
        _hasAuthorizedSourceAccess = State(
            initialValue: intent.sourceServer?.requiresBiometricUnlock != true
        )
        _showCloudflareOverrides = State(
            initialValue: !(intent.sourceServer?.cloudflareTeamDomainOverride ?? "").isEmpty
        )
    }

    var serverCount: Int {
        stateStore.servers.count
    }

    var isAtLimit: Bool {
        !isEditing && !stateStore.canAddServer(hasProAccess: storeManager.allowsProFeatures)
    }

    var assignmentWorkspaces: [Workspace] {
        stateStore.assignmentWorkspaces(
            for: sourceServer,
            hasProAccess: storeManager.allowsProFeatures
        )
    }

    var selectedWorkspace: Workspace? {
        if let workspaceID = form.workspaceID,
           let matchingWorkspace = assignmentWorkspaces.first(where: { $0.id == workspaceID }) {
            return matchingWorkspace
        }

        return assignmentWorkspaces.first
    }

    var workspaceEnvironmentNotice: String? {
        guard let sourceServer,
              let selectedWorkspace,
              selectedWorkspace.id != sourceServer.workspaceId,
              stateStore.moveRequiresEnvironmentFallback(
                sourceServer,
                destination: selectedWorkspace
              ) else {
            return nil
        }

        let resolvedEnvironment = stateStore.resolvedEnvironment(
            for: sourceServer,
            destination: selectedWorkspace,
            preferredEnvironment: form.environment
        )

        return String(
            format: String(localized: "\"%@\" isn't available in %@. The server will use %@ there."),
            sourceServer.environment.displayName,
            selectedWorkspace.name,
            resolvedEnvironment.displayName
        )
    }

    var workspaceAvailabilityHelpText: String? {
        guard assignmentWorkspaces.count <= 1 else {
            return nil
        }

        if stateStore.workspaces.count <= 1 {
            if isEditing {
                return String(localized: "No additional workspaces yet. Create one to move this server.")
            }

            return String(localized: "No additional workspaces yet. Create one to organize servers separately.")
        }

        return String(localized: "No additional workspace is available for this server right now.")
    }

    var automaticConnectionTestSnapshot: ServerFormModel.ConnectionSnapshot? {
        let snapshot = form.connectionSnapshot
        guard hasAuthorizedSourceAccess,
              form.shouldDetectSystemForIcon,
              form.isValid,
              !isLoadingCredentials,
              !isTestingConnection,
              !isSaving,
              operations.failure == nil,
              !operations.requiresUpgrade,
              !operations.hasCompletedConnectionTest(for: snapshot) else {
            return nil
        }
        return snapshot
    }

    var hasCustomStartupCommand: Bool {
        !form.remoteShellStartupAction.command
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    private var selectedRemoteSessionBackend: RemoteSessionBackendMetadata? {
        remoteSessionBackends.first {
            $0.identifier == form.remoteSessionBackendIdentifier
        }
    }

    var unsupportedManagedStartupBackend: RemoteSessionBackendMetadata? {
        guard form.transportSelection != .rex, form.remoteSessionEnabled,
              hasCustomStartupCommand,
              let backend = selectedRemoteSessionBackend,
              backend.managedStartupCommandSupport == .unsupported else {
            return nil
        }
        return backend
    }

    var isSaving: Bool { operations.isSaving }

    private var isLoadingCredentials: Bool { operations.isLoadingCredentials }

    var isTestingConnection: Bool { operations.isTestingConnection }

    var saveButtonDisabled: Bool {
        !form.isValid || isSaving || isAtLimit
            || isLoadingCredentials || isTestingConnection
            || unsupportedManagedStartupBackend != nil
    }

    var serverLimitAlertBinding: Binding<Bool> {
        Binding(
            get: { showingServerLimitAlert || operations.requiresUpgrade },
            set: { isPresented in
                showingServerLimitAlert = isPresented
                if !isPresented { operations.clearPresentation() }
            }
        )
    }

    var hostKeyTrustBinding: Binding<Bool> {
        Binding(
            get: { operations.hostKeyChallenge != nil },
            set: { if !$0 { operations.rejectHostKeyChallenge() } }
        )
    }

    var body: some View {
        ZStack {
            platformBody
                .opacity(hasAuthorizedSourceAccess ? 1 : 0)
                .allowsHitTesting(hasAuthorizedSourceAccess)
                .accessibilityHidden(!hasAuthorizedSourceAccess)

            if !hasAuthorizedSourceAccess {
                ProgressView("Authorizing…")
                    .controlSize(.large)
            }
        }
    }
}
