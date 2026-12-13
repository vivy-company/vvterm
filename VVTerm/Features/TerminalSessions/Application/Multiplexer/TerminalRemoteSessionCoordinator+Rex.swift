import Foundation
import RexClient
import RexCore
import RexTransport

extension TerminalRemoteSessionCoordinator {
    func usesRex(for server: Server) -> Bool {
        server.connectionMode == .rex || server.connectionMode == .rexSSH
            || (isEnabled(for: server.id) && backendIdentifier(for: server.id) == .rex)
    }

    func rexStartupPlan(
        paneID: UUID, server: Server, client: SSHClient, requestID: UUID,
        isCurrent: @MainActor @Sendable () -> Bool
    ) async throws -> TerminalShellStartupPlan {
        guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
        guard server.connectionMode.supportsRexPersistence else { throw RexConnectionError.unsupported }
        guard server.remoteShellStartupAction == nil else { throw SSHError.managedStartupCommandUnsupported("Rex") }
        let dedicated = server.connectionMode == .rex || server.connectionMode == .rexSSH
        let behavior: RemoteSessionStartupBehavior = sessionState.paneState(for: paneID)?.requestsRexPicker == true
            ? .ask : server.remoteSessionStartupBehaviorOverride ?? resolver.startupBehavior(for: server.id)
        let saved = attachment(for: paneID)?.attachment
        if !dedicated, behavior == .plainShell, saved?.identifier.backendIdentifier != .rex {
            clearAttachmentState(for: paneID)
            updateStatus(.off, for: paneID)
            return .plainShell
        }
        let endpoint = try await server.connectionMode == .rex
            ? RexEndpoint.direct(host: server.host, port: server.port)
            : client.rexEndpoint()
        let control = try await RexEndpoint.connect(endpoint)
        do {
            guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
            let selection: RemoteSessionAttachSelection
            if let saved, saved.identifier.backendIdentifier == .rex {
                selection = .attachExisting(saved)
            } else if behavior == .createManaged {
                selection = .createManaged
            } else {
                let sessions = try await RexRemoteSessionBackend.sessions(using: control)
                guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
                selection = await resolver.requestSelection(
                    requestID: requestID, entityID: paneID, backendIdentifier: .rex,
                    availableSessions: [], allowsPlainShell: !dedicated, rexSessions: sessions
                )
            }
            guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
            let runtime: RexTerminalRuntime
            switch selection {
            case .plainShell:
                guard !dedicated else { throw RexConnectionError.cancelled }
                await control.close()
                guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
                sessionState.updatePane(paneID) { $0.requestsRexPicker = false }
                clearAttachmentState(for: paneID)
                updateStatus(.off, for: paneID)
                return .plainShell
            case .newRexWindow(let sessionID):
                runtime = try await RexRemoteSessionBackend.newWindow(in: sessionID, using: control, retryKey: paneID)
            case .createManaged:
                runtime = try await RexRemoteSessionBackend.create(
                    using: control, directory: sessionState.paneState(for: paneID)?.workingDirectory,
                    retryKey: paneID, reusing: managedRexSession(for: paneID, serverID: server.id)
                )
            case .attachExisting(let attachment):
                runtime = try RexRemoteSessionBackend.restore(using: control, attachment: attachment)
            }
            guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
            // Save the server-issued IDs before opening data so a failed open never repeats creation.
            sessionState.updatePane(paneID) { $0.requestsRexPicker = false }
            setAttachment(for: paneID, identifier: runtime.attachment.identifier, ownership: runtime.attachment.ownership)
            clearResumeContext(for: paneID)
            prepareActivePane(for: paneID, serverID: server.id)
            sessionState.requestPersistence()
            try await client.registerRexShell(runtime)
            guard isCurrent(), !Task.isCancelled else {
                await client.closeShell(runtime.id)
                throw CancellationError()
            }
            return TerminalShellStartupPlan(
                command: nil, remoteSessionLifecycle: nil, mayExecuteUserStartupAction: false, rex: runtime
            )
        } catch {
            await control.close()
            throw error
        }
    }

    private func managedRexSession(for paneID: UUID, serverID: UUID) throws -> String? {
        // Prefer the source tab. A session label is neither unique nor proof of ownership.
        let source = sessionState.paneState(for: paneID)?.seedPaneId
        let panes = sessionState.tabs(for: serverID).reversed().flatMap(\.allPaneIds)
        for candidate in [source].compactMap({ $0 }) + panes {
            guard sessionState.paneState(for: candidate)?.serverId == serverID,
                  let saved = attachment(for: candidate)?.attachment,
                  saved.ownership == .managed, saved.identifier.backendIdentifier == .rex else { continue }
            return try RexTerminalRuntime.block(for: saved.identifier).sessionID
        }
        return nil
    }
}
