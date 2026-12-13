import Foundation

nonisolated struct SSHSessionConfig: Sendable {
    let host: String
    let port: Int
    let dialHost: String
    let dialPort: Int
    let hostKeyHost: String
    let hostKeyPort: Int
    let username: String
    let connectionMode: SSHConnectionMode
    let authMethod: AuthMethod
    let credentials: ServerCredentials

    var connectionTimeout: TimeInterval = 30
    let keyExchange: SSHKeyExchangePolicy
    let warnClassical: @Sendable (String) -> Void
    let keepAlive: SSHKeepAlivePolicy

    init(
        host: String,
        port: Int,
        dialHost: String? = nil,
        dialPort: Int? = nil,
        hostKeyHost: String? = nil,
        hostKeyPort: Int? = nil,
        username: String,
        connectionMode: SSHConnectionMode,
        authMethod: AuthMethod,
        credentials: ServerCredentials,
        connectionTimeout: TimeInterval = 30,
        keyExchange: SSHKeyExchangePolicy = .automatic,
        warnClassical: @escaping @Sendable (String) -> Void = { _ in },
        keepAlive: SSHKeepAlivePolicy = .enabled(
            intervalSeconds: SSHRuntimeSettings.defaultKeepAliveIntervalSeconds
        )
    ) {
        self.host = host
        self.port = port
        self.dialHost = dialHost ?? host
        self.dialPort = dialPort ?? port
        self.hostKeyHost = hostKeyHost ?? host
        self.hostKeyPort = hostKeyPort ?? port
        self.username = username
        self.connectionMode = connectionMode
        self.authMethod = authMethod
        self.credentials = credentials
        self.connectionTimeout = connectionTimeout
        self.keyExchange = keyExchange
        self.warnClassical = warnClassical
        self.keepAlive = keepAlive
    }
}
