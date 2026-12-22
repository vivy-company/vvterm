import Foundation

nonisolated enum RemoteFileDirectoryRequest: Sendable {
    case initial(candidates: [String])
    case directory(String)
    case link(String)

    struct Snapshot: Sendable {
        let path: String
        let entries: [RemoteFileEntry]
        let isTruncated: Bool
        var file: RemoteFileEntry?
    }

    static let entryLimit = 2_000

    func fetch(using service: any RemoteFileService) async throws -> Snapshot {
        try Task.checkCancellation()
        switch self {
        case .initial(let candidates):
            for candidate in candidates {
                do {
                    return try await Self.list(candidate, using: service)
                } catch {
                    try Task.checkCancellation()
                }
            }
            let home = try await service.resolveHomeDirectory()
            return try await Self.list(home, using: service)
        case .directory(let path):
            return try await Self.list(path, using: service)
        case .link(let path):
            let path = RemoteFilePath.normalize(path)
            let entry = try await service.stat(at: path)
            if entry.type == .directory {
                return try await Self.list(path, using: service)
            }
            return try await Self.list(RemoteFilePath.parent(of: path), including: entry, using: service)
        }
    }

    private static func list(
        _ path: String, including file: RemoteFileEntry? = nil, using service: any RemoteFileService
    ) async throws -> Snapshot {
        try Task.checkCancellation()
        let path = RemoteFilePath.normalize(path)
        let entries = try await service.listDirectory(at: path, maxEntries: entryLimit + 1)
        try Task.checkCancellation()
        var listing = cappedDirectoryListing(entries)
        if let file, !listing.entries.contains(where: { $0.path == file.path }) {
            // A direct link can name a file outside the bounded directory listing.
            if listing.entries.count == entryLimit { listing.entries.removeLast() }
            listing.entries.append(file)
        }
        return Snapshot(path: path, entries: listing.entries, isTruncated: listing.isTruncated, file: file)
    }

    static func cappedDirectoryListing(
        _ entries: [RemoteFileEntry]
    ) -> (entries: [RemoteFileEntry], isTruncated: Bool) {
        guard entries.count > entryLimit else { return (entries, false) }
        return (Array(entries.prefix(entryLimit)), true)
    }
}
