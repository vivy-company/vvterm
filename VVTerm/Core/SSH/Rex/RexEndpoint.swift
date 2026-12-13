import Foundation
import RexClient
import RexCore
import RexTransport

nonisolated enum RexEndpoint {
    static func direct(host: String, port: Int) throws -> Endpoint {
        if host.hasPrefix("/") { return try Endpoint.unix(path: host) }
        guard let port = UInt16(exactly: port), port != 0 else { throw RexConnectionError.invalidEndpoint }
        do { return try Endpoint.secure(host: host, port: port) }
        catch { throw RexConnectionError.invalidEndpoint }
    }

    // Rex reports socket paths as URLs. Decode only URLs, never literal filesystem paths.
    static func socketPath(fromURL text: String) -> String? {
        guard text.prefix(8).lowercased() == "unix:///",
              !text.contains("?"), !text.contains("#"),
              let path = String(text.dropFirst("unix://".count)).removingPercentEncoding,
              !path.hasPrefix("//"), path.count > 1,
              path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return path
    }

    static func socketPath(status: String) throws -> String {
        struct Status: Decodable { let endpoint: String }
        guard let endpoint = try? JSONDecoder().decode(Status.self, from: Data(status.utf8)).endpoint,
              let path = socketPath(fromURL: endpoint) else { throw RexConnectionError.missingServer }
        guard path.utf8.count < 108 else {
            throw RexConnectionError.invalidEndpoint
        }
        return path
    }

    static var statusCommand: String { command("server status --json") }

    static func dialCommand(path: String) -> String {
        command("--server \(RemoteTerminalBootstrap.shellQuoted(path)) __internal dial-stdio")
    }

    private static func command(_ arguments: String) -> String {
        RemoteTerminalBootstrap.wrapPOSIXShellCommand("""
        \(RemoteTerminalBootstrap.shellPathExport())
        if command -v rex >/dev/null 2>&1; then
            exec rex --autostart=false \(arguments)
        fi
        exec '/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex' --autostart=false \(arguments)
        """)
    }

    static func connect(_ endpoint: Endpoint) async throws -> RexClient {
        do { return try await RexClient.connect(to: endpoint, identity: ["kind": "app", "name": "VVTerm"]) }
        catch is CancellationError { throw CancellationError() }
        catch let error as RexConnectionError { throw error }
        catch let error as SSHError { throw error }
        catch RexError.invalidHandshake { throw RexConnectionError.handshake }
        catch RexError.timedOut { throw RexConnectionError.timeout }
        catch RexError.rejected { throw RexConnectionError.rejected }
        catch { throw RexConnectionError.connectionFailed }
    }
}

nonisolated enum RexConnectionError: LocalizedError {
    case invalidEndpoint, missingServer, connectionFailed, missingBlock, cancelled, unsupported, invalidInput

    case bridgeFailed, handshake, timeout, rejected

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: String(localized: "Check the Rex server address and port.")
        case .missingServer: String(localized: "Start Rex on the SSH host and make the rex command available.")
        case .connectionFailed: String(localized: "Cannot reach the Rex server. Check the address and server access.")
        case .bridgeFailed: String(localized: "SSH connected, but the Rex helper closed. Check that the SSH account can run rex and access the server socket.")
        case .handshake: String(localized: "Rex did not complete the handshake. VVTerm requires Rex API revision 31.")
        case .timeout: String(localized: "The Rex server did not respond in time.")
        case .rejected: String(localized: "The Rex server rejected the connection.")
        case .missingBlock: String(localized: "This Rex terminal is no longer available. Open a new tab to choose a session.")
        case .cancelled: String(localized: "Rex connection cancelled.")
        case .unsupported: String(localized: "Rex persistence requires a POSIX SSH host with the Rex command or a direct Rex connection.")
        case .invalidInput: String(localized: "Rex requires UTF-8 terminal input.")
        }
    }
}

extension SSHClient {
    func rexEndpoint() async throws -> Endpoint {
        guard let session, await remoteEnvironment().shellProfile.family == .posix else {
            throw RexConnectionError.unsupported
        }
        let status: String
        do {
            status = try await executeChecked(RexEndpoint.statusCommand, timeout: .seconds(8), maxOutputBytes: 65536)
        } catch is CancellationError { throw CancellationError() }
        catch { throw RexConnectionError.missingServer }
        let path = try RexEndpoint.socketPath(status: status)
        try validateShellStartupSession(session)
        return Endpoint(tunnel: { try await session.openRexChannel(path: path) })
    }
}

/// A separate SSH exec channel for each Rex control or data stream. No PTY.
actor RexSSHChannel: ByteChannel {
    private let session: SSHSession
    private let id: UUID
    private let output: TerminalOutputChannel
    private var remainder = Data()

    init(session: SSHSession, id: UUID, output: TerminalOutputChannel) {
        self.session = session
        self.id = id
        self.output = output
    }

    func read(maximum: Int) async throws -> Data {
        try Task.checkCancellation()
        if remainder.isEmpty {
            let data = await withTaskCancellationHandler {
                await output.nextValue()
            } onCancel: {
                Task { await self.close() }
            }
            guard let data else { throw RexConnectionError.bridgeFailed }
            remainder = data
        }
        let bytes = Data(remainder.prefix(maximum))
        remainder.removeFirst(bytes.count)
        return bytes
    }

    func write(_ data: Data) async throws {
        try await session.write(data, to: id)
    }

    func close() async {
        await session.closeShell(id)
    }
}
