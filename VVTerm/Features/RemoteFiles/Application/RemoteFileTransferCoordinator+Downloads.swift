import Combine
import Darwin
import Foundation

extension RemoteFileBrowserStore {
    func downloadFile(
        at remotePath: String,
        to localURL: URL,
        server: Server
    ) async throws {
        try await withRemoteFileService(for: server) { service in
            let entry = try await service.stat(at: remotePath)
            guard entry.type != .directory else {
                throw RemoteFileBrowserError.failed(
                    String(localized: "Select a destination folder to download a folder.")
                )
            }
            var byteBudget = RemoteFileTransferByteBudget()
            let limit = try self.downloadLimit(
                reportedBytes: entry.size,
                to: localURL,
                byteBudget: byteBudget
            )
            let downloadedBytes = try await self.downloadFileAtomically(
                at: remotePath,
                to: localURL,
                maxBytes: limit,
                using: service
            )
            try byteBudget.record(downloadedBytes)
        }
    }

    func downloadItem(
        _ entry: RemoteFileEntry,
        to localURL: URL,
        server: Server
    ) async throws {
        let destinationExisted = FileManager.default.fileExists(atPath: localURL.path)
        do {
            try await withRemoteFileService(for: server) { service in
                var traversalBudget = RemoteFileTraversalBudget()
                let plan = try await self.makeRemoteTransferPlan(
                    for: entry,
                    using: service,
                    symlinkPolicy: .resolveFiles,
                    depth: 0,
                    budget: &traversalBudget
                )
                var byteBudget = RemoteFileTransferByteBudget()
                try await self.downloadRemoteTransferPlan(
                    plan,
                    to: localURL,
                    operationRootURL: localURL,
                    using: service,
                    byteBudget: &byteBudget
                )
            }
        } catch {
            if !destinationExisted {
                try? FileManager.default.removeItem(at: localURL)
            }
            throw error
        }
    }

    func listDirectories(
        at path: String,
        server: Server
    ) async throws -> [RemoteFileEntry] {
        let normalizedPath = RemoteFilePath.normalize(path)
        let entries = try await withRemoteFileService(for: server) { service in
            try await service.listDirectory(at: normalizedPath, maxEntries: Self.directoryEntryLimit)
        }
        return entries
            .filter { $0.type == .directory }
            .sortedForBrowser(using: .name, direction: .ascending)
    }

    func performMutation(
        in tab: RemoteFileTab,
        server: Server,
        operation: @MainActor @escaping @Sendable (any RemoteFileService) async throws -> Void
    ) async throws {
        guard tab.serverId == server.id else {
            throw RemoteFileBrowserError.disconnected
        }

        try await withRemoteFileService(for: server) { service in
            try await operation(service)
        }
        await refresh(server: server, tab: tab)
    }

    func deleteDirectoryRecursively(
        at remotePath: String,
        using service: any RemoteFileService
    ) async throws {
        let normalizedPath = RemoteFilePath.normalize(remotePath)
        guard normalizedPath != "/",
              let rootName = normalizedPath.split(separator: "/").last.map(String.init) else {
            throw RemoteFileBrowserError.resourceLimitExceeded
        }
        let root = RemoteFileEntry(
            name: rootName,
            path: normalizedPath,
            type: .directory,
            size: nil,
            modifiedAt: nil,
            permissions: nil,
            symlinkTarget: nil
        )
        var budget = RemoteFileTraversalBudget()
        let plan = try await makeRemoteTransferPlan(
            for: root,
            using: service,
            symlinkPolicy: .preserve,
            depth: 0,
            budget: &budget
        )
        try await deleteRemoteTransferPlan(plan, using: service)
    }

    func localItemInfo(at url: URL) async throws -> LocalUploadItemInfo {
        try await Task.detached(priority: .utility) {
            try Task.checkCancellation()
            var fileStatus = Darwin.stat()
            let result = url.withUnsafeFileSystemRepresentation { path in
                guard let path else { return Int32(-1) }
                return Darwin.lstat(path, &fileStatus)
            }
            guard result == 0 else {
                throw RemoteFileBrowserError.failed(
                    String(localized: "The local file could not be inspected safely.")
                )
            }

            let fileType = fileStatus.st_mode & mode_t(S_IFMT)
            let kind: LocalUploadPlanNode.Kind
            switch fileType {
            case mode_t(S_IFREG):
                guard fileStatus.st_size >= 0 else {
                    throw RemoteFileTransferError.byteCountOverflow
                }
                kind = .regularFile(byteCount: UInt64(fileStatus.st_size))
            case mode_t(S_IFDIR):
                kind = .directory
            default:
                // Symlinks and special files are never followed or uploaded.
                throw RemoteFileBrowserError.failed(
                    String(localized: "Only regular files and folders can be uploaded.")
                )
            }

            return LocalUploadItemInfo(
                name: url.lastPathComponent,
                identity: LocalFileIdentity(
                    device: UInt64(bitPattern: Int64(fileStatus.st_dev)),
                    inode: UInt64(fileStatus.st_ino)
                ),
                kind: kind
            )
        }.value
    }

    func localDirectoryContents(at url: URL, maxEntries: Int) async throws -> [URL] {
        try await Task.detached(priority: .utility) {
            let fileManager = FileManager.default
            var enumerationFailed = false
            guard let enumerator = fileManager.enumerator(
                at: url,
                includingPropertiesForKeys: nil,
                options: [.skipsSubdirectoryDescendants],
                errorHandler: { _, _ in
                    enumerationFailed = true
                    return false
                }
            ) else {
                throw RemoteFileBrowserError.resourceLimitExceeded
            }
            var contents: [URL] = []
            contents.reserveCapacity(min(maxEntries, 256))
            while let child = enumerator.nextObject() as? URL {
                try Task.checkCancellation()
                guard contents.count < maxEntries else {
                    throw RemoteFileTransferError.directoryEntryLimit(maximum: maxEntries)
                }
                contents.append(child)
            }
            guard !enumerationFailed else {
                throw RemoteFileBrowserError.resourceLimitExceeded
            }
            return contents.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
        }.value
    }

    func makeLocalUploadPlan(
        at localURL: URL,
        depth: Int,
        traversalBudget: inout RemoteFileTraversalBudget,
        byteBudget: inout RemoteFileTransferByteBudget,
        visitedIdentities: inout Set<LocalFileIdentity>
    ) async throws -> LocalUploadPlanNode {
        try Task.checkCancellation()
        try traversalBudget.admit(depth: depth)
        let itemInfo = try await localItemInfo(at: localURL)
        guard visitedIdentities.insert(itemInfo.identity).inserted else {
            throw RemoteFileBrowserError.resourceLimitExceeded
        }
        let name = try RemoteFileLeaf(validating: itemInfo.name).value

        switch itemInfo.kind {
        case .regularFile(let byteCount):
            try byteBudget.record(byteCount)
            return LocalUploadPlanNode(
                sourceURL: localURL,
                name: name,
                identity: itemInfo.identity,
                kind: itemInfo.kind,
                children: []
            )
        case .directory:
            let allowedChildren = try traversalBudget.directoryReadLimit()
            let childURLs = try await localDirectoryContents(
                at: localURL,
                maxEntries: allowedChildren
            )
            var children: [LocalUploadPlanNode] = []
            children.reserveCapacity(childURLs.count)
            for childURL in childURLs {
                children.append(try await makeLocalUploadPlan(
                    at: childURL,
                    depth: depth + 1,
                    traversalBudget: &traversalBudget,
                    byteBudget: &byteBudget,
                    visitedIdentities: &visitedIdentities
                ))
            }
            return LocalUploadPlanNode(
                sourceURL: localURL,
                name: name,
                identity: itemInfo.identity,
                kind: itemInfo.kind,
                children: children
            )
        }
    }

    func uploadLocalTransferPlan(
        _ plan: LocalUploadPlanNode,
        to remoteDirectoryPath: String,
        remoteName: String? = nil,
        using client: any RemoteFileService,
        progressTracker: TransferProgressTracker? = nil,
        traversalBudget: inout RemoteFileTraversalBudget
    ) async throws {
        try Task.checkCancellation()
        try traversalBudget.checkTime()
        let currentItem = try await localItemInfo(at: plan.sourceURL)
        guard currentItem.identity == plan.identity else {
            throw RemoteFileBrowserError.resourceLimitExceeded
        }

        let targetName = remoteName ?? plan.name
        let targetLeaf = try RemoteFileLeaf(validating: targetName)
        let remotePath = RemoteFilePath.appending(targetLeaf, to: remoteDirectoryPath)
        progressTracker?.reportCurrentItem(targetName)

        switch (plan.kind, currentItem.kind) {
        case (.directory, .directory):
            try await ensureRemoteDirectoryExists(
                at: remotePath,
                permissions: 0o755,
                using: client
            )
            progressTracker?.advance(currentItemName: targetName)
            for child in plan.children {
                try await uploadLocalTransferPlan(
                    child,
                    to: remotePath,
                    using: client,
                    progressTracker: progressTracker,
                    traversalBudget: &traversalBudget
                )
            }
        case (.regularFile(let plannedBytes), .regularFile(let currentBytes)):
            guard currentBytes == plannedBytes else {
                throw RemoteFileBrowserError.resourceLimitExceeded
            }
            try await client.upload(
                fileAt: plan.sourceURL,
                to: remotePath,
                expectedBytes: plannedBytes,
                permissions: Int32(0o644)
            )
            try Task.checkCancellation()
            progressTracker?.advance(currentItemName: targetName)
        default:
            throw RemoteFileBrowserError.resourceLimitExceeded
        }
    }

    enum TransferSymlinkPolicy: Equatable {
        case preserve
        case resolveFiles
    }
}
