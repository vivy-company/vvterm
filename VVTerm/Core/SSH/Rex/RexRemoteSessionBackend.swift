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
    }

    static func sessions(using client: RexClient) async throws -> [SessionGroup] {
        var groups: [SessionGroup] = []
        for session in try await client.sessions() {
            try Task.checkCancellation()
            // list_blocks includes detached blocks that are absent from the window layout.
            do {
                let view = try await client.attach(session.id).view
                let blocks = try await client.blocks(in: session.id)
                try await client.detach(session.id)
                let terminals = try blocks.compactMap { pane -> Choice? in
                    guard pane.creator == "com.superlogical.terminal"
                        || pane.flavor?.hasPrefix("com.superlogical.terminal.") == true else { return nil }
                    let block = Block(sessionID: session.id, blockID: pane.id)
                    let window = view.windows?.first { $0.id == pane.windowID }
                    return Choice(id: try RexTerminalRuntime.identifier(for: block),
                                  window: window?.label, label: pane.label)
                }
                groups.append(SessionGroup(id: session.id, label: session.label, terminals: terminals))
            } catch RexError.server(_, 404, _) {
                // A session can be removed between the list and attach operations.
                continue
            }
        }
        return groups
    }

    static func newWindow(in session: String, using client: RexClient, retryKey: UUID) async throws -> RexTerminalRuntime {
        try await client.attach(session)
        let block = try await client.newWindow(in: session, focus: false, retryKey: retryKey.uuidString).terminal
        return try RexTerminalRuntime(client: client, block: block, ownership: .managedBlock)
    }

    static func create(using client: RexClient, directory: String?, retryKey: UUID) async throws -> RexTerminalRuntime {
        let shell = Shell(directory: directory == "~" ? nil : directory)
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
