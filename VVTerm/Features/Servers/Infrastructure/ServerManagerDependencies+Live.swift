import Foundation

extension CloudKitSyncCoordinator: ServerSyncRepository {
    func clearPendingServerAndWorkspaceMutations(accept: () throws -> Void) throws {
        // A running drain owns a snapshot and may already be sending one of these writes.
        if isDraining, snapshot().contains(where: { ServerPendingCloudKitPayloadCodec.contains($0.payload) }) {
            throw ServerDataMutationTransactionError.recoveryPending
        }
        try removeAll(
            where: { ServerPendingCloudKitPayloadCodec.contains($0.payload) },
            committing: accept
        )
    }

    func enqueueServerUpsert(_ server: Server) throws {
        try enqueue(.serverUpsert(server))
    }

    func enqueueServerDelete(_ server: Server) throws {
        try enqueue(.serverDelete(server))
    }

    func enqueueServerDataMutations(_ mutations: [ServerPendingMutation]) throws {
        try enqueueAtomically(try mutations.map(PendingCloudKitMutation.init))
    }

    func enqueueWorkspaceUpsert(_ workspace: Workspace) throws {
        try enqueue(.workspaceUpsert(workspace))
    }

    func enqueueWorkspaceDelete(_ workspace: Workspace) throws {
        try enqueue(.workspaceDelete(workspace))
    }

    func pendingServerMutations() throws -> [ServerPendingMutation] {
        try readySnapshot().compactMap(ServerPendingMutation.init)
    }

    func removePendingServerMutation(_ mutationID: UUID) throws {
        try remove(mutationID)
    }

}

extension KeychainManager: ServerManagerCredentialRepository {
    func cleanupCredentials(for server: Server) throws {
        try deleteCredentials(for: server.id)
        guard try !hasCredentials(for: server) else {
            throw ServerCredentialCleanupError.incomplete
        }
    }
}
extension AppLockManager: ProtectedServerActionAuthorizing {
    func authorize(_ server: Server, for action: ServerProtectedAction) async -> Bool {
        switch action {
        case .delete:
            return await authorizeProtectedServerAction(server, action: .delete)
        }
    }
}
extension KnownHostsManager: ServerKnownHostRepository {}

extension ServerManagerDependencies {
    static func live(
        defaults: UserDefaults,
        serverCloud: ServerCloudKitClient,
        credentialRepository: any ServerManagerCredentialRepository,
        knownHosts: any ServerKnownHostRepository,
        actionAuthorizer: any ProtectedServerActionAuthorizing,
        syncRepository: any ServerSyncRepository,
        didDeleteServerLocalData: @escaping (UUID) -> Void,
        defaultWorkspaceName: @escaping () -> String,
        now: @escaping () -> Date,
        makeID: @escaping () -> UUID
    ) -> Self {
        let stateStore = ServerStateStore(
            dependencies: ServerStateStoreDependencies(
                localRepository: ServerLocalStore(defaults: defaults),
                preferences: ServerManagerUserDefaultsPreferences(defaults: defaults),
                isSyncEnabled: { SyncSettings.isEnabled(in: defaults) },
                now: now,
                makeID: makeID,
                defaultWorkspaceName: defaultWorkspaceName
            )
        )
        return Self(
            stateStore: stateStore,
            remoteRepository: serverCloud,
            syncRepository: syncRepository,
            credentialRepository: credentialRepository,
            actionAuthorizer: actionAuthorizer,
            knownHosts: knownHosts,
            didDeleteServerLocalData: didDeleteServerLocalData,
            isRemoteSchemaError: ServerCloudKitClient.isSchemaError,
            now: now,
            makeID: makeID
        )
    }
}

private extension ServerPendingMutation {
    init?(_ mutation: PendingCloudKitMutation) {
        guard let payload = try? ServerPendingCloudKitPayloadCodec.decode(mutation.payload) else {
            return nil
        }
        self.init(id: mutation.id, payload: payload, createdAt: mutation.createdAt)
    }
}

private extension PendingCloudKitMutation {
    init(_ mutation: ServerPendingMutation) throws {
        self.init(
            id: mutation.id,
            payload: try ServerPendingCloudKitPayloadCodec.encode(mutation.payload),
            createdAt: mutation.createdAt
        )
    }
}

private enum ServerCredentialCleanupError: LocalizedError {
    case incomplete

    var errorDescription: String? {
        "The server credentials are still present after cleanup."
    }
}
