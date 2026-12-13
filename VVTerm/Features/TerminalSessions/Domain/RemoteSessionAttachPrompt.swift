import Foundation

struct RemoteSessionSelectionInfo: Identifiable, Equatable {
    let attachment: RemoteSessionAttachment
    let attachedClientCount: Int?
    let containerCount: Int?

    var id: RemoteSessionIdentifier { attachment.identifier }
    var displayName: String { id.rawValue }
}

struct RemoteSessionAttachPrompt: Identifiable, Equatable {
    /// Unique shell-start request that owns this prompt.
    let id: UUID
    let paneId: UUID
    let backendIdentifier: RemoteSessionBackendIdentifier
    let backendName: String
    let existingSessions: [RemoteSessionSelectionInfo]
    var allowsPlainShell = true
    var rexSessions: [RexRemoteSessionBackend.SessionGroup] = []
}

enum RemoteSessionAttachSelection: Equatable {
    case createManaged
    case newRexWindow(sessionID: String)
    case attachExisting(RemoteSessionAttachment)
    case plainShell
}
