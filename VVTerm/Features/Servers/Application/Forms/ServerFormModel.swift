import Foundation

nonisolated enum ServerTransportSelection: String, CaseIterable, Identifiable, Equatable, Sendable {
    case standard
    case tailscale
    case rex
    case mosh
    case eternalTerminal
    case cloudflare

    var id: String { rawValue }

    var connectionMode: SSHConnectionMode {
        switch self {
        case .standard:
            return .standard
        case .tailscale:
            return .tailscale
        case .rex: return .rex
        case .mosh:
            return .mosh
        case .eternalTerminal:
            return .eternalTerminal
        case .cloudflare:
            return .cloudflare
        }
    }

    init(server: Server) {
        switch server.connectionMode {
        case .standard:
            self = .standard
        case .tailscale:
            self = .tailscale
        case .rex, .rexSSH: self = .rex
        case .mosh:
            self = .mosh
        case .eternalTerminal:
            self = .eternalTerminal
        case .cloudflare:
            self = .cloudflare
        }
    }
}

nonisolated struct ServerFormModel: Equatable, Sendable {
    nonisolated enum WakeOnLANSavePlan: Equatable, Sendable {
        case clearConfiguration
        case configured(WakeOnLANConfiguration)
        case resolveAutomatically
    }

    nonisolated struct ConnectionSnapshot: Equatable, Sendable {
        let host: String
        let port: String
        let eternalTerminalPort: String
        let username: String
        let transportSelection: ServerTransportSelection
        let authMethod: AuthMethod
        let password: String
        let sshKey: String
        let sshPassphrase: String
        let sshPublicKey: String
        let cloudflareAccessMode: CloudflareAccessMode
        let cloudflareClientID: String
        let cloudflareClientSecret: String
        let cloudflareTeamDomainOverride: String
    }

    var name: String
    var host: String
    var rexAddress: String
    var port: String
    var eternalTerminalPort: String
    var username: String
    var transportSelection: ServerTransportSelection
    var authMethod: AuthMethod
    var iconSelection: ServerIconSelection
    private(set) var detectedSystemIdentity: RemoteSystemIdentity?
    var password: String
    var sshKey: String
    var sshPassphrase: String
    var sshPublicKey: String
    var cloudflareAccessMode: CloudflareAccessMode
    var cloudflareClientID: String
    var cloudflareClientSecret: String
    var cloudflareTeamDomainOverride: String
    var cloudflareAppDomainOverride: String
    var autoWakeOnLANEnabled: Bool
    var workspaceID: UUID?
    var environment: ServerEnvironment
    var notes: String
    var requiresBiometricUnlock: Bool
    var remoteSessionEnabled: Bool
    var remoteSessionBackendIdentifier: RemoteSessionBackendIdentifier
    var remoteSessionStartupBehavior: RemoteSessionStartupBehavior
    var remoteShellStartupAction: RemoteShellStartupActionFormModel
    private var detectedSystemEndpoint: ServerRemoteEndpoint?

    init(
        server: Server? = nil,
        workspaceID: UUID? = nil,
        defaultRemoteSessionEnabled: Bool,
        defaultRemoteSessionBackendIdentifier: RemoteSessionBackendIdentifier,
        defaultRemoteSessionStartupBehavior: RemoteSessionStartupBehavior
    ) {
        name = server?.name ?? ""
        host = server?.host ?? ""
        rexAddress = server.flatMap(RexAddress.init(server:))?.text ?? ""
        port = String(server?.port ?? 22)
        eternalTerminalPort = String(server?.eternalTerminalPort ?? 2022)
        username = server?.username ?? ""
        transportSelection = server.map(ServerTransportSelection.init) ?? .standard
        authMethod = server?.authMethod ?? .password
        iconSelection = server?.iconSelection ?? .automatic
        detectedSystemIdentity = server?.detectedSystemIdentity
        password = ""
        sshKey = ""
        sshPassphrase = ""
        sshPublicKey = ""
        cloudflareAccessMode = server?.cloudflareAccessMode ?? .oauth
        cloudflareClientID = ""
        cloudflareClientSecret = ""
        cloudflareTeamDomainOverride = server?.cloudflareTeamDomainOverride ?? ""
        cloudflareAppDomainOverride = server?.cloudflareAppDomainOverride ?? ""
        autoWakeOnLANEnabled = server?.autoWakeOnLANEnabled ?? false
        self.workspaceID = server?.workspaceId ?? workspaceID
        environment = server?.environment ?? .production
        notes = server?.notes ?? ""
        requiresBiometricUnlock = server?.requiresBiometricUnlock ?? false
        remoteSessionEnabled = server?.remoteSessionEnabledOverride
            ?? defaultRemoteSessionEnabled
        remoteSessionBackendIdentifier = server?.remoteSessionBackendIdentifier
            ?? defaultRemoteSessionBackendIdentifier
        remoteSessionStartupBehavior = server?.remoteSessionStartupBehaviorOverride
            ?? defaultRemoteSessionStartupBehavior
        remoteShellStartupAction = RemoteShellStartupActionFormModel(
            action: server?.remoteShellStartupAction
        )
        detectedSystemEndpoint = server.flatMap { server in
            guard server.detectedSystemIdentity != nil else { return nil }
            return ServerRemoteEndpoint(server: server)
        }
    }

    mutating func changeTransport(to selection: ServerTransportSelection) {
        if selection == .rex, rexAddress.isEmpty, !host.isEmpty {
            if host.contains("://") || host.hasPrefix("/") {
                rexAddress = host
            } else {
                let rexPort = port == "22" ? 443 : Int(port) ?? 443
                rexAddress = RexAddress.https(host: host, port: rexPort).text
            }
        }
        transportSelection = selection
    }

    var parsedRexAddress: RexAddress? {
        transportSelection == .rex ? RexAddress(rexAddress) : nil
    }

    var effectiveMode: SSHConnectionMode {
        if case .ssh = parsedRexAddress { return .rexSSH }
        return transportSelection.connectionMode
    }

    var shouldDetectSystemForIcon: Bool {
        iconSelection == .automatic && transportSelection != .rex
    }

    var effectiveBackend: RemoteSessionBackendIdentifier {
        transportSelection == .rex ? .rex : remoteSessionBackendIdentifier
    }

    var usesPersistence: Bool { transportSelection == .rex || remoteSessionEnabled }

    private var effectiveName: String {
        guard name.isEmpty, let address = parsedRexAddress else { return name }
        if case .socket(let path) = address { return (path as NSString).lastPathComponent }
        return address.host
    }

    var isValid: Bool {
        guard !effectiveName.isEmpty, hasValidCredentials else { return false }
        if transportSelection == .rex { return parsedRexAddress != nil }
        return !host.isEmpty && validPort(port)
            && (transportSelection != .eternalTerminal || validPort(eternalTerminalPort))
            && (!remoteSessionEnabled || remoteSessionBackendIdentifier != .rex
                || (transportSelection.connectionMode.supportsRexPersistence
                    && remoteShellStartupAction.commandForPersistence() == nil))
            && remoteShellStartupAction.isValid(remoteSessionEnabled: remoteSessionEnabled)
    }

    var effectiveUsername: String {
        if case .ssh(let user, _, _) = parsedRexAddress { return user }
        if transportSelection == .rex { return "" }
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "root" : trimmed
    }

    var connectionSnapshot: ConnectionSnapshot {
        ConnectionSnapshot(
            host: transportSelection == .rex ? rexAddress : host,
            port: transportSelection == .rex ? "" : port,
            eternalTerminalPort: eternalTerminalPort,
            username: effectiveUsername,
            transportSelection: transportSelection,
            authMethod: authMethod,
            password: password,
            sshKey: sshKey,
            sshPassphrase: sshPassphrase,
            sshPublicKey: sshPublicKey,
            cloudflareAccessMode: cloudflareAccessMode,
            cloudflareClientID: cloudflareClientID,
            cloudflareClientSecret: cloudflareClientSecret,
            cloudflareTeamDomainOverride: cloudflareTeamDomainOverride
        )
    }

    var currentDetectedSystemIdentity: RemoteSystemIdentity? {
        detectedSystemEndpoint == endpointSnapshot ? detectedSystemIdentity : nil
    }

    func wakeOnLANSavePlan(existingServer: Server?) -> WakeOnLANSavePlan {
        if let existingServer,
           Self.normalizedHost(existingServer.host) == Self.normalizedHost(host),
           let configuration = existingServer.wakeOnLANConfiguration {
            return .configured(configuration)
        }
        return autoWakeOnLANEnabled ? .resolveAutomatically : .clearConfiguration
    }

    mutating func applyPrefill(
        name: String,
        host: String,
        port: Int,
        username: String?
    ) {
        self.name = name
        self.host = host
        self.port = String(port)
        if let username, !username.isEmpty {
            self.username = username
        }
    }

    mutating func apply(_ credentials: ServerCredentials, for server: Server) {
        if server.connectionMode.usesSSHCredentials {
            switch server.authMethod {
            case .password:
                password = credentials.password ?? ""
            case .sshKey, .sshKeyWithPassphrase:
                if let privateKey = credentials.privateKey,
                   let key = String(data: privateKey, encoding: .utf8) {
                    sshKey = key
                }
                if server.authMethod == .sshKeyWithPassphrase {
                    sshPassphrase = credentials.passphrase ?? ""
                }
            }
        }

        sshPublicKey = credentials.publicKey.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        cloudflareClientID = credentials.cloudflareClientID ?? ""
        cloudflareClientSecret = credentials.cloudflareClientSecret ?? ""
    }

    mutating func applyDetectedSystemIdentity(_ identity: RemoteSystemIdentity) {
        detectedSystemIdentity = identity
        detectedSystemEndpoint = endpointSnapshot
    }

    func makeServer(
        id: UUID,
        workspaceID: UUID,
        createdAt: Date
    ) -> Server {
        Server(
            id: id,
            workspaceId: workspaceID,
            environment: environment,
            name: effectiveName,
            host: parsedRexAddress?.host ?? host,
            port: parsedRexAddress?.port ?? Int(port) ?? 22,
            eternalTerminalPort: Int(eternalTerminalPort) ?? 2022,
            username: effectiveUsername,
            connectionMode: effectiveMode,
            authMethod: effectiveMode.usesSSHCredentials ? authMethod : .password,
            iconSelection: iconSelection,
            detectedSystemIdentity: currentDetectedSystemIdentity,
            cloudflareAccessMode: transportSelection == .cloudflare ? cloudflareAccessMode : nil,
            cloudflareTeamDomainOverride: transportSelection == .cloudflare
                ? normalizedOptional(cloudflareTeamDomainOverride)
                : nil,
            cloudflareAppDomainOverride: transportSelection == .cloudflare
                ? normalizedOptional(cloudflareAppDomainOverride)
                : nil,
            autoWakeOnLANEnabled: autoWakeOnLANEnabled,
            notes: notes.isEmpty ? nil : notes,
            requiresBiometricUnlock: requiresBiometricUnlock,
            remoteSessionEnabledOverride: usesPersistence,
            remoteSessionBackendIdentifier: effectiveBackend,
            remoteSessionStartupBehaviorOverride: transportSelection == .rex ? .ask : remoteSessionStartupBehavior,
            remoteShellStartupCommand: transportSelection == .rex ? nil : remoteShellStartupAction.commandForPersistence(),
            createdAt: createdAt
        )
    }

    func makeCredentials(serverID: UUID) -> ServerCredentials {
        var credentials = ServerCredentials(serverId: serverID)

        guard effectiveMode.usesSSHCredentials else {
            return credentials
        }

        switch authMethod {
        case .password:
            credentials.password = password
        case .sshKey:
            credentials.sshKey = sshKey.data(using: .utf8)
            credentials.publicKey = nonEmptyData(sshPublicKey)
        case .sshKeyWithPassphrase:
            credentials.sshKey = sshKey.data(using: .utf8)
            credentials.sshPassphrase = sshPassphrase
            credentials.publicKey = nonEmptyData(sshPublicKey)
        }

        if transportSelection == .cloudflare, cloudflareAccessMode == .serviceToken {
            credentials.cloudflareClientID = normalizedOptional(cloudflareClientID)
            credentials.cloudflareClientSecret = normalizedOptional(cloudflareClientSecret)
        }

        return credentials
    }

    private var hasValidCredentials: Bool {
        guard effectiveMode.usesSSHCredentials else {
            return true
        }

        if transportSelection == .cloudflare,
           cloudflareAccessMode == .serviceToken,
           (normalizedOptional(cloudflareClientID) == nil
                || normalizedOptional(cloudflareClientSecret) == nil) {
            return false
        }

        switch authMethod {
        case .password:
            return !password.isEmpty
        case .sshKey:
            return !sshKey.isEmpty
        case .sshKeyWithPassphrase:
            return !sshKey.isEmpty && !sshPassphrase.isEmpty
        }
    }

    private var endpointSnapshot: ServerRemoteEndpoint {
        ServerRemoteEndpoint(
            host: parsedRexAddress?.host ?? host,
            sshPort: parsedRexAddress?.port ?? Int(port),
            connectionMode: effectiveMode,
            eternalTerminalPort: Int(eternalTerminalPort),
            cloudflareTeamDomainOverride: cloudflareTeamDomainOverride,
            cloudflareAppDomainOverride: cloudflareAppDomainOverride
        )
    }

    private func validPort(_ value: String) -> Bool {
        Int(value).map { (1...65_535).contains($0) } == true
    }

    private static func normalizedHost(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func normalizedOptional(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func nonEmptyData(_ value: String) -> Data? {
        value.isEmpty ? nil : value.data(using: .utf8)
    }
}
