import Foundation
import os

/// Terminals, files and stats can each open a separate SSH session for one server.
nonisolated final class SSHKeyExchangeWarnings: Sendable {
    private struct Endpoint: Hashable {
        let serverID: UUID
        let host: String
        let port: Int

        init(_ config: SSHSessionConfig) {
            serverID = config.credentials.serverId
            host = config.hostKeyHost
            port = config.hostKeyPort
        }
    }

    private struct State {
        var sessions: Set<ObjectIdentifier> = []
        var warned = false

        mutating func record(_ session: ObjectIdentifier, hybrid: Bool) -> Bool {
            sessions.insert(session)
            guard !hybrid, !warned else { return false }
            warned = true
            return true
        }
    }

    private let active = OSAllocatedUnfairLock(initialState: [Endpoint: State]())
    private let warn: @Sendable (String) -> Void

    init(warn: @escaping @Sendable (String) -> Void = { _ in }) {
        self.warn = warn
    }

    func record(_ session: ObjectIdentifier, config: SSHSessionConfig, hybrid: Bool) {
        let endpoint = Endpoint(config)
        let shouldWarn = active.withLock {
            $0[endpoint, default: State()].record(session, hybrid: hybrid)
        }
        if shouldWarn { warn(endpoint.host) }
    }

    func end(_ session: ObjectIdentifier, config: SSHSessionConfig) {
        let endpoint = Endpoint(config)
        active.withLock { states in
            states[endpoint]?.sessions.remove(session)
            if states[endpoint]?.sessions.isEmpty == true {
                states[endpoint] = nil
            }
        }
    }
}
