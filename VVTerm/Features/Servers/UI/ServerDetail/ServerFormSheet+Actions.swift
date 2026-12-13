import SwiftUI

extension ServerFormSheet {
    private func buildServer(id: UUID, createdAt: Date) -> Server {
        intent.preservingSourceMetadata(
            in: form.makeServer(
                id: id,
                workspaceID: selectedWorkspace?.id
                    ?? assignmentWorkspaces.first?.id
                    ?? stateStore.workspaces.first?.id
                    ?? makeID(),
                createdAt: createdAt
            )
        )
    }

    func sectionHeader(_ title: LocalizedStringKey) -> some View {
        #if os(iOS)
        Text(title)
            .font(.caption)
            .foregroundStyle(.secondary)
            .textCase(nil)
        #else
        Text(title)
        #endif
    }

    func applyPrefill(_ prefill: ServerFormPrefill) {
        form.applyPrefill(
            name: prefill.name,
            host: prefill.host,
            port: prefill.port,
            username: prefill.username
        )
        resetConnectionTestState()
    }

    func reconcileAssignmentWorkspace() {
        if form.workspaceID == nil {
            form.workspaceID = assignmentWorkspaces.first?.id
        }

        guard let selectedWorkspace else { return }

        form.environment = ServerMoveSupport.resolveEnvironment(
            currentEnvironment: sourceServer?.environment ?? form.environment,
            preferredEnvironment: form.environment,
            destination: selectedWorkspace
        )
    }

    func runConnectionTest(force: Bool) async {
        if let sourceServer {
            guard await appLockManager.authorizeProtectedServerAction(
                sourceServer,
                action: .testConnection
            ) else { return }
        }

        let snapshot = form.connectionSnapshot
        guard force || !operations.hasCompletedConnectionTest(for: snapshot) else { return }
        let serverID = intent.serverID(makeID: makeID)
        operations.startConnectionTest(
            server: buildServer(id: serverID, createdAt: intent.createdAt(now: now)),
            credentials: form.makeCredentials(serverID: serverID),
            snapshot: snapshot,
            onDetectedSystem: { identity in
                form.applyDetectedSystemIdentity(identity)
            }
        )
    }

    func rejectHostKeyChallenge() {
        operations.rejectHostKeyChallenge()
    }

    func approveHostKeyChallengeAndRetest() {
        guard operations.approveHostKeyChallenge() else { return }
        Task {
            await runConnectionTest(force: true)
        }
    }

    func saveServer() {
        let serverID = intent.serverID(makeID: makeID)
        let wakeOnLANSavePlan = form.wakeOnLANSavePlan(
            existingServer: intent.editedServer
        )
        let newServer = buildServer(
            id: serverID,
            createdAt: intent.createdAt(now: now)
        )
        operations.save(
            mutation: intent.mutation(for: newServer),
            credentials: form.makeCredentials(serverID: serverID),
            systemDetection: form.shouldDetectSystemForIcon
                && !operations.hasCompletedConnectionTest(for: form.connectionSnapshot)
                ? .attempt
                : .skip,
            wakeOnLANPlan: wakeOnLANSavePlan,
            hasProAccess: storeManager.allowsProFeatures,
            authorize: {
                guard let editedServer = intent.editedServer else { return true }
                return await appLockManager.authorizeProtectedServerAction(
                    editedServer,
                    action: .save
                )
            },
            onSaved: { savedServer in
                onSave(savedServer)
                dismiss()
            }
        )
    }

    var operationFailureMessage: String? {
        if let connectionTestFailure = operations.connectionTestFailure {
            return connectionTestFailure.message
        }
        guard let failure = operations.failure else { return nil }
        switch failure {
        case .operation(let message):
            return message
        case .credentialLoad(let message):
            return String(
                format: String(localized: "Failed to load credentials: %@"),
                message
            )
        case .storedKeyLoad(let message):
            return String(
                format: String(localized: "Failed to load key: %@"),
                message
            )
        case .wakeOnLANUnavailable:
            return String(
                localized: "Could not detect the server's MAC address. Make sure it is online, then try again."
            )
        }
    }

    func presentLocalDiscovery() {
        guard localDiscoveryPresentation == nil else { return }
        localDiscoveryPresentation = LocalDeviceDiscoveryPresentation(
            makeManager: makeLocalDiscoveryManager
        )
    }
}
