import Combine
import Darwin
import Foundation

extension RemoteFileBrowserStore {
    func makeRemoteTransferPlan(
        for entry: RemoteFileEntry,
        using service: any RemoteFileService,
        symlinkPolicy: TransferSymlinkPolicy,
        depth: Int,
        budget: inout RemoteFileTraversalBudget
    ) async throws -> RemoteFileTransferPlanNode {
        try Task.checkCancellation()
        try budget.admit(depth: depth)
        let safeEntry = try validatedTransferEntry(entry)
        let effectiveEntry: RemoteFileEntry

        if safeEntry.type == .symlink, symlinkPolicy == .resolveFiles {
            let resolved = try await service.stat(at: safeEntry.path)
            guard resolved.type != .directory else {
                throw RemoteFileBrowserError.resourceLimitExceeded
            }
            effectiveEntry = RemoteFileEntry(
                name: safeEntry.name,
                path: safeEntry.path,
                type: resolved.type,
                size: resolved.size,
                modifiedAt: resolved.modifiedAt,
                permissions: resolved.permissions,
                symlinkTarget: safeEntry.symlinkTarget ?? resolved.symlinkTarget
            )
        } else {
            effectiveEntry = safeEntry
        }

        guard effectiveEntry.type == .directory else {
            return RemoteFileTransferPlanNode(entry: effectiveEntry, children: [])
        }

        let allowedChildren = try budget.directoryReadLimit()
        let listedChildren = try await service.listDirectory(
            at: effectiveEntry.path,
            maxEntries: allowedChildren + 1
        )
        guard listedChildren.count <= allowedChildren else {
            throw RemoteFileTransferError.directoryEntryLimit(
                maximum: budget.limits.maxEntriesPerDirectory
            )
        }

        var children: [RemoteFileTransferPlanNode] = []
        children.reserveCapacity(listedChildren.count)
        for child in listedChildren {
            let safeChild = try validatedTransferEntry(child, parentPath: effectiveEntry.path)
            children.append(try await makeRemoteTransferPlan(
                for: safeChild,
                using: service,
                symlinkPolicy: symlinkPolicy,
                depth: depth + 1,
                budget: &budget
            ))
        }
        return RemoteFileTransferPlanNode(entry: effectiveEntry, children: children)
    }

    func downloadRemoteTransferPlan(
        _ plan: RemoteFileTransferPlanNode,
        to localURL: URL,
        operationRootURL: URL,
        using service: any RemoteFileService,
        byteBudget: inout RemoteFileTransferByteBudget
    ) async throws {
        try Task.checkCancellation()
        if plan.entry.type == .directory {
            try await createLocalDirectory(at: localURL)
            for child in plan.children {
                let leaf = try RemoteFileLeaf(validating: child.entry.name)
                let childURL = try RemoteFileLocalPath.descendant(
                    named: leaf,
                    in: localURL,
                    operationRootURL: operationRootURL,
                    isDirectory: child.entry.type == .directory
                )
                try await downloadRemoteTransferPlan(
                    child,
                    to: childURL,
                    operationRootURL: operationRootURL,
                    using: service,
                    byteBudget: &byteBudget
                )
            }
            return
        }

        let limit = try downloadLimit(
            reportedBytes: plan.entry.size,
            to: localURL,
            byteBudget: byteBudget
        )
        let downloadedBytes = try await downloadFileAtomically(
            at: plan.entry.path,
            to: localURL,
            maxBytes: limit,
            using: service
        )
        try byteBudget.record(downloadedBytes)
    }

    func copyRemoteTransferPlan(
        _ plan: RemoteFileTransferPlanNode,
        to remoteDirectoryPath: String,
        operationRootPath: String,
        sourceService: any RemoteFileService,
        destinationService: any RemoteFileService,
        progressTracker: TransferProgressTracker?,
        destinationCapacity: RemoteFileFilesystemCapacity,
        byteBudget: inout RemoteFileTransferByteBudget
    ) async throws {
        try Task.checkCancellation()
        let leaf = try RemoteFileLeaf(validating: plan.entry.name)
        let remotePath = RemoteFilePath.appending(leaf, to: remoteDirectoryPath)
        guard RemoteFilePath.isStrictDescendant(remotePath, of: operationRootPath) else {
            throw RemoteFileBrowserError.destinationEscapedRoot
        }

        if plan.entry.type == .directory {
            try await ensureRemoteDirectoryExists(
                at: remotePath,
                permissions: Int32(plan.entry.permissions ?? 0o755),
                using: destinationService
            )
            progressTracker?.advance(currentItemName: plan.entry.name)
            for child in plan.children {
                try await copyRemoteTransferPlan(
                    child,
                    to: remotePath,
                    operationRootPath: operationRootPath,
                    sourceService: sourceService,
                    destinationService: destinationService,
                    progressTracker: progressTracker,
                    destinationCapacity: destinationCapacity,
                    byteBudget: &byteBudget
                )
            }
            return
        }

        let temporaryURL = try temporaryStorage.makeTransferFileURL(for: plan.entry)
        defer { temporaryStorage.removeItem(at: temporaryURL) }
        let limit = try downloadLimit(
            reportedBytes: plan.entry.size,
            to: temporaryURL,
            byteBudget: byteBudget
        )
        try await sourceService.downloadFile(at: plan.entry.path, to: temporaryURL, maxBytes: limit)
        let downloadedBytes = try downloadedFileSize(at: temporaryURL)
        try byteBudget.record(downloadedBytes)
        try byteBudget.validateUploadCapacity(destinationCapacity)
        try await destinationService.upload(
            fileAt: temporaryURL,
            to: remotePath,
            expectedBytes: downloadedBytes,
            permissions: Int32(plan.entry.permissions ?? 0o644)
        )
        progressTracker?.advance(currentItemName: plan.entry.name)
    }

    func deleteRemoteTransferPlan(
        _ plan: RemoteFileTransferPlanNode,
        using service: any RemoteFileService
    ) async throws {
        for child in plan.children {
            try await deleteRemoteTransferPlan(child, using: service)
        }
        if plan.entry.type == .directory {
            try await service.deleteDirectory(at: plan.entry.path)
        } else {
            try await service.deleteFile(at: plan.entry.path)
        }
    }

    func countRemoteTransferUnits(
        for entries: [RemoteFileEntry],
        using client: any RemoteFileService
    ) async throws -> Int {
        var budget = RemoteFileTraversalBudget()
        var totalUnitCount = 0
        for entry in entries {
            let plan = try await makeRemoteTransferPlan(
                for: entry,
                using: client,
                symlinkPolicy: .resolveFiles,
                depth: 0,
                budget: &budget
            )
            totalUnitCount += plan.unitCount
        }
        return max(1, totalUnitCount)
    }

    func countRemoteTransferUnits(
        for entry: RemoteFileEntry,
        using client: any RemoteFileService
    ) async throws -> Int {
        try await countRemoteTransferUnits(for: [entry], using: client)
    }

    func validatedTransferEntry(
        _ entry: RemoteFileEntry,
        parentPath: String? = nil
    ) throws -> RemoteFileEntry {
        let leaf = try RemoteFileLeaf(validating: entry.name)
        let normalizedPath = RemoteFilePath.normalize(entry.path)
        let expectedPath = RemoteFilePath.appending(
            leaf,
            to: parentPath ?? RemoteFilePath.parent(of: normalizedPath)
        )
        guard normalizedPath == expectedPath else {
            throw RemoteFileBrowserError.invalidEntryName
        }
        return RemoteFileEntry(
            name: leaf.value,
            path: normalizedPath,
            type: entry.type,
            size: entry.size,
            modifiedAt: entry.modifiedAt,
            permissions: entry.permissions,
            symlinkTarget: entry.symlinkTarget
        )
    }

    func downloadedFileSize(at url: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.uint64Value ?? 0
    }

    func downloadFileAtomically(
        at remotePath: String,
        to localURL: URL,
        maxBytes: UInt64,
        using service: any RemoteFileService
    ) async throws -> UInt64 {
        let fileManager = FileManager.default
        let stagingURL = localURL.deletingLastPathComponent().appendingPathComponent(
            ".vvterm-download-\(UUID().uuidString).partial",
            isDirectory: false
        )
        defer { try? fileManager.removeItem(at: stagingURL) }

        try await service.downloadFile(at: remotePath, to: stagingURL, maxBytes: maxBytes)
        let downloadedBytes = try downloadedFileSize(at: stagingURL)

        if fileManager.fileExists(atPath: localURL.path) {
            _ = try fileManager.replaceItemAt(localURL, withItemAt: stagingURL)
        } else {
            try fileManager.moveItem(at: stagingURL, to: localURL)
        }
        return downloadedBytes
    }

    func reportedByteCount(for plans: [RemoteFileTransferPlanNode]) throws -> UInt64? {
        var total: UInt64 = 0
        var hasUnknownSize = false

        func add(_ node: RemoteFileTransferPlanNode) throws {
            if node.entry.type != .directory {
                guard let size = node.entry.size else {
                    hasUnknownSize = true
                    return
                }
                let result = total.addingReportingOverflow(size)
                guard !result.overflow else {
                    throw RemoteFileTransferError.byteCountOverflow
                }
                total = result.partialValue
            }
            for child in node.children {
                try add(child)
            }
        }

        for plan in plans {
            try add(plan)
        }
        return hasUnknownSize ? nil : total
    }

    func downloadLimit(
        reportedBytes: UInt64?,
        to localURL: URL,
        byteBudget: RemoteFileTransferByteBudget
    ) throws -> UInt64 {
        try byteBudget.downloadLimit(
            reportedBytes: reportedBytes,
            availableCapacity: availableDownloadCapacity(at: localURL)
        )
    }

    func availableDownloadCapacity(at localURL: URL) throws -> UInt64 {
        let directoryURL = localURL.deletingLastPathComponent()
        let values = try directoryURL.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        )
        if let capacity = values.volumeAvailableCapacityForImportantUsage,
           let exactCapacity = UInt64(exactly: capacity) {
            return exactCapacity
        }

        let attributes = try FileManager.default.attributesOfFileSystem(
            forPath: directoryURL.path
        )
        guard let capacity = (attributes[.systemFreeSize] as? NSNumber)?.uint64Value else {
            throw RemoteFileBrowserError.resourceLimitExceeded
        }
        return capacity
    }

    func ensureRemoteDirectoryExists(
        at remotePath: String,
        permissions: Int32,
        using client: any RemoteFileService
    ) async throws {
        do {
            let existingEntry = try await client.lstat(at: remotePath)
            guard existingEntry.type == .directory else {
                throw RemoteFileBrowserError.failed(
                    String(
                        format: String(localized: "\"%@\" already exists and is not a folder."),
                        existingEntry.name.isEmpty ? remotePath : existingEntry.name
                    )
                )
            }
        } catch let error as RemoteFileBrowserError {
            guard case .pathNotFound = error else { throw error }
            try await client.createDirectory(at: remotePath, permissions: permissions)
        } catch {
            throw error
        }
    }

    func uniqueTransferEntries(_ entries: [RemoteFileEntry]) -> [RemoteFileEntry] {
        var seenPaths: Set<String> = []
        return entries.filter { seenPaths.insert($0.path).inserted }
    }

    func createLocalDirectory(at url: URL) async throws {
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }.value
    }

    func withSecurityScopedAccess<T>(
        to urls: [URL],
        operation: () async throws -> T
    ) async throws -> T {
        let accessedURLs = urls.map { url in
            (url: url, accessed: url.startAccessingSecurityScopedResource())
        }
        defer {
            for entry in accessedURLs where entry.accessed {
                entry.url.stopAccessingSecurityScopedResource()
            }
        }
        return try await operation()
    }
}
