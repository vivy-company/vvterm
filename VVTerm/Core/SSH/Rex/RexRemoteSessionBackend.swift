import Foundation
import RexClient
import RexCore

/// Rex provides a terminal stream directly. It has no PTY attach command.
nonisolated enum RexRemoteSessionBackend {
    static let metadata = RemoteSessionBackendMetadata(
        identifier: .rex,
        displayName: "Rex",
        installationGuideURL: URL(string: "https://www.superlogical.com/rex/docs")!,
        managedStartupCommandSupport: .unsupported
    )

    struct SessionGroup: Identifiable, Equatable, Sendable {
        let id: String
        let label: String
        let terminals: [Choice]
    }

    struct Choice: Identifiable, Equatable, Sendable {
        let id: RemoteSessionIdentifier
        let window: String?
        let label: String?
        let program: String?
        let title: String?
    }

    static func sessions(using client: RexClient) async throws -> [SessionGroup] {
        var groups: [SessionGroup] = []
        for session in try await client.sessions() {
            try Task.checkCancellation()
            // list_blocks includes detached blocks that are absent from the window layout.
            do {
                let view = try await client.attach(session.id).view
                let terminals = try await choices(in: view, using: client)
                try await client.detach(session.id)
                groups.append(SessionGroup(id: session.id, label: session.label, terminals: terminals))
            } catch RexError.server(_, 404, _) {
                // A session can be removed between the list and attach operations.
                continue
            }
        }
        return groups
    }

    private static func choices(in view: SessionView, using client: RexClient) async throws -> [Choice] {
        let terminals = try await client.blocks(in: view.sessionID).filter {
            $0.creator == "com.superlogical.terminal"
                || $0.flavor?.hasPrefix("com.superlogical.terminal.") == true
        }
        // Each terminal needs two requests. Keep below the client's 32-request limit.
        return try await withThrowingTaskGroup(of: (Int, Choice).self) { group in
            var rows = [Choice?](repeating: nil, count: terminals.count)
            for (index, pane) in terminals.enumerated() {
                try Task.checkCancellation()
                if index >= 8, let (slot, choice) = try await group.next() { rows[slot] = choice }
                group.addTask {
                    let block = Block(sessionID: view.sessionID, blockID: pane.id)
                    let window = view.windows?.first { $0.id == pane.windowID }
                    async let process = metadata(.terminalProcess, on: block, using: client)
                    async let title = metadata(.terminalTitle, on: block, using: client)
                    let choice = try await Choice(
                        id: RexTerminalRuntime.identifier(for: block), window: window?.label, label: pane.label,
                        program: programName(from: process), title: title?["title"]?.string
                    )
                    return (index, choice)
                }
            }
            for try await (slot, choice) in group { rows[slot] = choice }
            return rows.compactMap { $0 }
        }
    }

    private static func metadata(_ method: BlockMethod, on block: Block, using client: RexClient) async throws -> JSON? {
        do {
            return try await client.call(method, on: block, timeout: .seconds(2)).payload
        } catch RexError.server, RexError.timedOut {
            // A terminal can still be opened when its process or title is unavailable.
            return nil
        }
    }

    static func programName(from payload: JSON?) -> String? {
        for process in [payload?["foreground"], payload?["child"]] {
            for key in ["script", "argv0", "name"] {
                guard let value = process?[key]?.string,
                      let file = value.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { continue }
                let name = file.drop(while: { $0 == "-" }).trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { return name }
            }
        }
        return nil
    }

    static func newWindow(in session: String, using client: RexClient, retryKey: UUID) async throws -> RexTerminalRuntime {
        try await client.attach(session)
        let block = try await client.newWindow(in: session, focus: false, retryKey: retryKey.uuidString).terminal
        return try RexTerminalRuntime(client: client, block: block, ownership: .managedBlock)
    }

    static func create(
        using client: RexClient, directory: String?, retryKey: UUID, reusing session: String? = nil
    ) async throws -> RexTerminalRuntime {
        let shell = Shell(directory: directory == "~" ? nil : directory)
        if let session {
            do {
                try await client.attach(session)
                let window = try await client.newWindow(
                    in: session, shell: shell, focus: false, retryKey: retryKey.uuidString
                )
                return try RexTerminalRuntime(client: client, block: window.terminal, ownership: .managed)
            } catch RexError.server("session_not_found", 404, _) {
                // The last window may have closed while the picker was open.
            }
        }
        let block = try await client.create(label: "VVTerm", shell: shell, retryKey: retryKey.uuidString).terminal
        return try RexTerminalRuntime(client: client, block: block, ownership: .managed)
    }

    static func restore(using client: RexClient, attachment: RemoteSessionAttachment) throws -> RexTerminalRuntime {
        try RexTerminalRuntime(client: client, block: RexTerminalRuntime.block(for: attachment.identifier),
                               ownership: attachment.ownership)
    }
}

extension SSHClient {
    func terminateRexBlock(_ identifier: RemoteSessionIdentifier) async throws {
        guard let runtime = rexShells.values.first(where: { $0.attachment.identifier == identifier }) else { return }
        try await runtime.terminateManagedBlock()
    }
}
