#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

nonisolated struct ServerGroupDrag: Codable, Transferable {
    let serverID: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .data).visibility(.ownProcess)
    }
}
#endif
