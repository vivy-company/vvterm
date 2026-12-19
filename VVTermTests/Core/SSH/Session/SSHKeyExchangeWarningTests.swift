import Foundation
import os
import Testing
@testable import VVTerm

struct SSHKeyExchangeWarningTests {
    private let serverID = UUID()
    private let warnings = OSAllocatedUnfairLock(initialState: [String]())

    private let factory: SSHClientFactory

    init() {
        factory = SSHClientFactory(
            warnClassical: { [warnings] host in warnings.withLock { $0.append(host) } },
            runtimeSettings: { SSHRuntimeSettings(keepAliveEnabled: false, keepAliveIntervalSeconds: 30) },
            hostKeyVerifier: TestingSSHHostKeyVerifier(),
            moshBootstrap: TestingSSHMoshBootstrap()
        )
    }

    private func session(id: UUID? = nil, host: String = "example.test", port: Int = 22) async -> SSHSession {
        SSHSession(
            config: SSHSessionConfig(
                host: host, port: port, username: "test", connectionMode: .standard, authMethod: .password,
                credentials: ServerCredentials(serverId: id ?? serverID)
            ),
            keyExchangeWarnings: await factory.makeClient().keyExchangeWarnings,
            hostKeyVerifier: TestingSSHHostKeyVerifier()
        )
    }

    @Test
    func openingAnotherTerminalWarnsOnlyOnceUntilLastSessionEnds() async {
        let first = await session()
        let second = await session()
        await first.recordVerifiedKeyExchange(hybrid: false)
        await second.recordVerifiedKeyExchange(hybrid: false)
        #expect(warnings.withLock { $0.count } == 1)

        await first.disconnect()
        let files = await session()
        await files.recordVerifiedKeyExchange(hybrid: false)
        #expect(warnings.withLock { $0.count } == 1)

        await second.disconnect()
        await files.disconnect()
        let reconnect = await session()
        await reconnect.recordVerifiedKeyExchange(hybrid: false)
        #expect(warnings.withLock { $0.count } == 2)
        await reconnect.disconnect()
    }

    @Test
    func hybridSessionKeepsTheWarningUntilTransportLoss() async {
        let hybrid = await session()
        await hybrid.recordVerifiedKeyExchange(hybrid: true)
        #expect(warnings.withLock { $0.isEmpty })

        for _ in 0..<2 {
            let fallback = await session()
            await fallback.recordVerifiedKeyExchange(hybrid: false)
            await fallback.disconnect()
        }
        #expect(warnings.withLock { $0.count } == 1)

        await hybrid.invalidateTransport()
        let reconnect = await session()
        await reconnect.recordVerifiedKeyExchange(hybrid: false)
        #expect(warnings.withLock { $0.count } == 2)
        await reconnect.disconnect()
    }

    @Test
    func independentServersAndChangedEndpointsWarnSeparately() async {
        let sessions = await [session(), session(id: UUID()), session(port: 2222), session(host: "other.test")]
        for connection in sessions {
            await connection.recordVerifiedKeyExchange(hybrid: false)
        }
        #expect(warnings.withLock { $0 } == ["example.test", "example.test", "example.test", "other.test"])
        for connection in sessions { await connection.disconnect() }
    }

    @Test
    func abortedSessionDoesNotSuppressReconnectDuringCleanup() async {
        let aborted = await session()
        await aborted.recordVerifiedKeyExchange(hybrid: false)
        aborted.abort()

        let reconnect = await session()
        await reconnect.recordVerifiedKeyExchange(hybrid: false)
        #expect(warnings.withLock { $0.count } == 2)
        await aborted.disconnect()
        let another = await session()
        await another.recordVerifiedKeyExchange(hybrid: false)
        #expect(warnings.withLock { $0.count } == 2)
        await reconnect.disconnect()
        await another.disconnect()
    }

    @Test
    func simultaneousSessionsWarnOnce() async {
        var sessions: [SSHSession] = []
        for _ in 0..<8 { sessions.append(await session()) }
        await withTaskGroup(of: Void.self) { group in
            for connection in sessions {
                group.addTask { await connection.recordVerifiedKeyExchange(hybrid: false) }
            }
        }
        #expect(warnings.withLock { $0.count } == 1)
        for connection in sessions { await connection.disconnect() }
    }
}
