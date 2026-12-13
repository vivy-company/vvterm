import Combine
import Darwin
import Foundation

extension RemoteFileBrowserStore {
    struct LocalUploadItemInfo: Sendable {
        let name: String
        let identity: LocalFileIdentity
        let kind: LocalUploadPlanNode.Kind
    }

    final class TransferProgressTracker {
        private(set) var completedUnitCount = 0
        let totalUnitCount: Int
        let onProgress: (@MainActor @Sendable (TransferProgress) -> Void)?

        init(
            totalUnitCount: Int,
            onProgress: (@MainActor @Sendable (TransferProgress) -> Void)?
        ) {
            self.totalUnitCount = max(1, totalUnitCount)
            self.onProgress = onProgress
        }

        @MainActor
        func reportCurrentItem(_ currentItemName: String) {
            onProgress?(
                TransferProgress(
                    completedUnitCount: min(completedUnitCount, totalUnitCount),
                    totalUnitCount: totalUnitCount,
                    currentItemName: currentItemName
                )
            )
        }

        @MainActor
        func advance(currentItemName: String) {
            completedUnitCount += 1
            onProgress?(
                TransferProgress(
                    completedUnitCount: min(completedUnitCount, totalUnitCount),
                    totalUnitCount: totalUnitCount,
                    currentItemName: currentItemName
                )
            )
        }
    }

    func upload(
        data: Data,
        to remotePath: String,
        server: Server,
        permissions: Int32 = 0o600,
        strategy: SSHUploadStrategy = .automatic
    ) async throws {
        try await withRemoteFileService(for: server) { service in
            try await service.upload(
                data,
                to: remotePath,
                permissions: permissions,
                strategy: strategy
            )
        }
    }

    func createDirectory(
        at remotePath: String,
        in tab: RemoteFileTab,
        server: Server,
        permissions: Int32 = 0o755
    ) async throws {
        try await performMutation(in: tab, server: server) { service in
            try await service.createDirectory(at: remotePath, permissions: permissions)
        }
    }

    func createDirectory(
        named directoryName: String,
        in remoteDirectoryPath: String,
        tab: RemoteFileTab,
        server: Server,
        permissions: Int32 = 0o755
    ) async throws {
        let leaf = try RemoteFileLeaf(validating: RemoteFilePathPolicy.validatedName(directoryName))
        let remotePath = RemoteFilePath.appending(leaf, to: remoteDirectoryPath)
        try await createDirectory(at: remotePath, in: tab, server: server, permissions: permissions)
    }

    func renameItem(
        at sourcePath: String,
        to destinationPath: String,
        in tab: RemoteFileTab,
        server: Server
    ) async throws {
        try await performMutation(in: tab, server: server) { service in
            try await service.renameItem(at: sourcePath, to: destinationPath)
        }
    }

    func deleteFile(
        at remotePath: String,
        in tab: RemoteFileTab,
        server: Server
    ) async throws {
        try await performMutation(in: tab, server: server) { service in
            try await service.deleteFile(at: remotePath)
        }
    }

    func deleteDirectory(
        at remotePath: String,
        in tab: RemoteFileTab,
        server: Server
    ) async throws {
        try await performMutation(in: tab, server: server) { [self] service in
            try await deleteDirectoryRecursively(at: remotePath, using: service)
        }
    }

    func deleteItem(
        at remotePath: String,
        in tab: RemoteFileTab,
        server: Server,
        type: RemoteFileType? = nil
    ) async throws {
        switch type {
        case .directory:
            try await deleteDirectory(at: remotePath, in: tab, server: server)
        case .file, .symlink, .other, nil:
            try await deleteFile(at: remotePath, in: tab, server: server)
        }
    }

    func setPermissions(
        _ entry: RemoteFileEntry,
        permissions: UInt32,
        in tab: RemoteFileTab,
        server: Server
    ) async throws {
        guard tab.serverId == server.id else {
            throw RemoteFileBrowserError.disconnected
        }

        let updatedEntry = try await withRemoteFileService(for: server) { service in
            try await service.setPermissions(at: entry.path, permissions: permissions)
            return try await service.lstat(at: entry.path)
        }

        let requestedPermissionBits = permissions & 0o7777
        let updatedPermissionBits = (updatedEntry.permissions ?? 0) & 0o7777
        if updatedPermissionBits != requestedPermissionBits {
            throw RemoteFileBrowserError.failed(
                String(
                    localized: "This server accepted the request, but the file permissions did not change. Some remote systems, including many Windows SFTP servers, do not support POSIX chmod."
                )
            )
        }

        updateState(for: tab) { state in
            if let index = state.entries.firstIndex(where: { $0.path == entry.path }) {
                state.entries[index] = updatedEntry
            }

            if state.selectedEntryPath == entry.path,
               let payload = state.viewerPayload,
               payload.entry.path == entry.path {
                state.viewerPhase = .loaded(RemoteFileViewerPayload(
                    previewKind: payload.previewKind,
                    entry: updatedEntry,
                    textPreview: payload.textPreview,
                    previewFileURL: payload.previewFileURL,
                    isTruncated: payload.isTruncated,
                    unavailableMessage: payload.unavailableMessage,
                    requiresExplicitDownload: payload.requiresExplicitDownload,
                    previewByteCount: payload.previewByteCount
                ))
            }
        }
    }

    func uploadFilesResolvingConflicts(
        at urls: [URL],
        to directoryPath: String,
        in tab: RemoteFileTab,
        server: Server,
        onProgress: (@MainActor @Sendable (TransferProgress) -> Void)? = nil
    ) async throws {
        guard tab.serverId == server.id else {
            throw RemoteFileBrowserError.disconnected
        }

        let destinationDirectory = RemoteFilePath.normalize(directoryPath)
        try await withSecurityScopedAccess(to: urls) {
            try Task.checkCancellation()
            let limits = RemoteFileTransferLimits.standard
            guard !urls.isEmpty else { return }
            guard urls.count <= limits.maxEntries else {
                throw RemoteFileTransferError.entryLimit(maximum: limits.maxEntries)
            }
            var traversalBudget = RemoteFileTraversalBudget(limits: limits)
            var byteBudget = RemoteFileTransferByteBudget(limits: limits)
            var visitedIdentities: Set<LocalFileIdentity> = []
            var plans: [LocalUploadPlanNode] = []
            plans.reserveCapacity(urls.count)
            for url in urls {
                plans.append(try await makeLocalUploadPlan(
                    at: url,
                    depth: 0,
                    traversalBudget: &traversalBudget,
                    byteBudget: &byteBudget,
                    visitedIdentities: &visitedIdentities
                ))
            }

            let progressTracker = TransferProgressTracker(
                totalUnitCount: plans.reduce(0) { $0 + $1.unitCount },
                onProgress: onProgress
            )

            try await withRemoteFileService(for: server) { [self] service in
                let capacity = try await service.fileSystemCapacity(at: destinationDirectory)
                try byteBudget.validateUploadCapacity(capacity)
                var reservedNames: Set<String> = []

                for plan in plans {
                    try Task.checkCancellation()
                    let resolution = try await conflictResolver.resolveName(
                        for: plan.name,
                        in: destinationDirectory,
                        policy: .keepBoth,
                        using: service,
                        reservedNames: &reservedNames
                    )
                    try await uploadLocalTransferPlan(
                        plan,
                        to: destinationDirectory,
                        remoteName: resolution.resolvedName,
                        using: service,
                        progressTracker: progressTracker,
                        traversalBudget: &traversalBudget
                    )
                }
            }
        }

        clearViewer(for: tab)
        await refresh(server: server, tab: tab)
    }

    func copyEntries(
        _ entries: [RemoteFileEntry],
        from sourceServerId: UUID,
        to destinationDirectoryPath: String,
        destinationTab: RemoteFileTab,
        destinationServer: Server,
        onProgress: (@MainActor @Sendable (TransferProgress) -> Void)? = nil
    ) async throws {
        guard destinationTab.serverId == destinationServer.id,
              let sourceServer = server(for: sourceServerId) else {
            throw RemoteFileBrowserError.disconnected
        }

        let uniqueEntries = uniqueTransferEntries(entries)
        guard !uniqueEntries.isEmpty else { return }

        let destinationDirectory = RemoteFilePath.normalize(destinationDirectoryPath)
        let plans = try await withRemoteFileService(for: sourceServer) { service in
            var traversalBudget = RemoteFileTraversalBudget()
            var plans: [RemoteFileTransferPlanNode] = []
            for entry in uniqueEntries {
                plans.append(try await self.makeRemoteTransferPlan(
                    for: entry,
                    using: service,
                    symlinkPolicy: .resolveFiles,
                    depth: 0,
                    budget: &traversalBudget
                ))
            }
            return plans
        }
        let progressTracker = TransferProgressTracker(
            totalUnitCount: plans.reduce(0) { $0 + $1.unitCount },
            onProgress: onProgress
        )

        try await withRemoteFileService(for: sourceServer) { sourceService in
            try await self.withRemoteFileService(for: destinationServer) { destinationService in
                var byteBudget = RemoteFileTransferByteBudget()
                let destinationCapacity = try await destinationService.fileSystemCapacity(
                    at: destinationDirectory
                )
                if let reportedBytes = try self.reportedByteCount(for: plans) {
                    var reportedBudget = RemoteFileTransferByteBudget()
                    try reportedBudget.record(reportedBytes)
                    try reportedBudget.validateUploadCapacity(destinationCapacity)
                }
                for plan in plans {
                    try await self.copyRemoteTransferPlan(
                        plan,
                        to: destinationDirectory,
                        operationRootPath: destinationDirectory,
                        sourceService: sourceService,
                        destinationService: destinationService,
                        progressTracker: progressTracker,
                        destinationCapacity: destinationCapacity,
                        byteBudget: &byteBudget
                    )
                }
            }
        }

        clearViewer(for: destinationTab)
        await refresh(server: destinationServer, tab: destinationTab)
    }
}
