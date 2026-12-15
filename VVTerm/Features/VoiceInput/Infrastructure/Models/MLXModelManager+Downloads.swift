import Foundation
import Combine
import os.log

extension MLXModelManager {
    func downloadModel() async {
        guard !operationState.isShutdown else { return }
        statusTask?.cancel()
        let modelId = normalizedModelId
        guard !modelId.isEmpty else {
            state = .failed(String(localized: "Model ID is required"))
            return
        }
        guard let manifest = MLXModelCatalog.downloadManifest(for: modelId, kind: kind) else {
            state = .failed(MLXModelDownloadError.unsupportedModel.localizedDescription)
            return
        }
        guard let operationID = operationState.start() else { return }

        let finalDirectory = Self.modelDirectory(
            for: kind,
            modelId: modelId,
            modelsRoot: storageRoot
        )
        let stagingDirectory = finalDirectory
            .deletingLastPathComponent()
            .appendingPathComponent(".\(finalDirectory.lastPathComponent)-\(operationID.uuidString).download", isDirectory: true)
        let context = DownloadContext(
            modelID: modelId,
            manifest: manifest,
            finalDirectory: finalDirectory,
            stagingDirectory: stagingDirectory
        )
        activeContext = context
        completedBytes = 0
        currentFileBytes = 0
        expectedTotalBytes = manifest.expectedBytes ?? 0
        downloadStartTime = Date()
        state = .downloading(DownloadProgress(
            fraction: 0,
            bytesDownloaded: 0,
            totalBytes: expectedTotalBytes,
            estimatedSecondsRemaining: nil
        ))

        do {
            let fileManager = FileManager.default
            try fileManager.createDirectory(at: storageRoot, withIntermediateDirectories: true)
            let capacity = try Self.availableStorageCapacity(at: storageRoot)
            expectedTotalBytes = try MLXModelDownloadBudget.validate(
                manifest: manifest,
                currentRepositoryBytes: Self.directorySizeBytes(storageRoot),
                availableCapacity: capacity
            )
            if fileManager.fileExists(atPath: context.stagingDirectory.path) {
                try fileManager.removeItem(at: context.stagingDirectory)
            }
            try fileManager.createDirectory(at: context.stagingDirectory, withIntermediateDirectories: true)

            let items = try resolveDownloadItems(context: context)
            guard operationState.isActive(operationID: operationID) else { return }

            for item in items {
                currentFileBytes = 0
                try await download(item, operationID: operationID)
                guard operationState.isActive(operationID: operationID) else { return }
                try await item.verify()
                guard operationState.isActive(operationID: operationID) else { return }
                completedBytes = Self.addingBytes(completedBytes, item.expectedBytes)
            }

            try Data(manifest.revision.utf8).write(
                to: context.stagingDirectory.appendingPathComponent(MLXModelDownloadManifest.markerFilename),
                options: .atomic
            )
            try MLXModelStorageInstaller.install(
                stagingDirectory: context.stagingDirectory,
                finalDirectory: context.finalDirectory
            )
            try? MLXModelLegacyAdopter.removeIncompatibleDownloads(
                root: storageRoot,
                kind: kind,
                modelID: modelId
            )
            for directory in pendingLegacyCleanup
                where FileManager.default.fileExists(atPath: directory.path) {
                try? FileManager.default.removeItem(at: directory)
            }
            pendingLegacyCleanup.removeAll()
            guard operationState.finish(operationID: operationID) else { return }
            activeContext = nil
            state = .ready
            refreshStorageUsage()
        } catch {
            try? FileManager.default.removeItem(at: context.stagingDirectory)
            guard operationState.finish(operationID: operationID) else { return }
            activeContext = nil
            logger.error("Failed to download MLX model: \(error.localizedDescription)")
            state = .failed(error.localizedDescription)
        }
    }

    nonisolated static func isModelAvailable(kind: MLXModelKind, modelId: String) -> Bool {
        isModelAvailable(kind: kind, modelId: modelId, modelsRoot: modelsRoot)
    }

    nonisolated static func isModelAvailable(
        kind: MLXModelKind,
        modelId: String,
        modelsRoot: URL
    ) -> Bool {
        let normalized = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              let manifest = MLXModelCatalog.downloadManifest(for: normalized, kind: kind) else {
            return false
        }
        let directory = modelDirectory(for: kind, modelId: normalized, modelsRoot: modelsRoot)
        let marker = directory.appendingPathComponent(MLXModelDownloadManifest.markerFilename)
        guard let revisionData = try? Data(contentsOf: marker),
              String(data: revisionData, encoding: .utf8) == manifest.revision else {
            return false
        }
        let config = directory.appendingPathComponent("config.json")
        let weights = weightFiles(in: directory, allowedExtensions: allowedWeightExtensions(for: kind))
        guard FileManager.default.fileExists(atPath: config.path), !weights.isEmpty else { return false }
        return manifest.files.allSatisfy { file in
            let url = directory.appendingPathComponent(file.localFilename)
            let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            return size.map(Int64.init) == file.expectedBytes
        }
    }

    nonisolated static func modelDirectory(for kind: MLXModelKind, modelId: String) -> URL {
        modelDirectory(for: kind, modelId: modelId, modelsRoot: modelsRoot)
    }

    nonisolated static func modelDirectory(
        for kind: MLXModelKind,
        modelId: String,
        modelsRoot: URL
    ) -> URL {
        MLXModelStorageLayout.currentDirectory(root: modelsRoot, kind: kind, modelID: modelId)
    }

    nonisolated static func weightFiles(in directory: URL, allowedExtensions: Set<String>) -> [URL] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        return files.filter { allowedExtensions.contains($0.pathExtension.lowercased()) }
    }

    nonisolated static func allowedWeightExtensions(for kind: MLXModelKind) -> Set<String> {
        return Set(["safetensors", "npz"])
    }

    var normalizedModelId: String {
        modelId.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func modelSelectionDidChange(from previousModelID: String) {
        guard !operationState.isShutdown else { return }
        recordPendingLegacyCleanup(for: previousModelID)
        if let activeContext, activeContext.modelID != normalizedModelId {
            cancelActiveDownload()
        }
        refreshStatus()
    }

    private func recordPendingLegacyCleanup(for previousModelID: String) {
        let previous = previousModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !previous.isEmpty, previous != normalizedModelId else { return }

        for directory in MLXModelStorageLayout.legacyDirectories(
            root: storageRoot,
            kind: kind,
            modelID: previous
        ) where FileManager.default.fileExists(atPath: directory.path) {
            pendingLegacyCleanup.insert(directory)
        }

        let current = Self.modelDirectory(
            for: kind,
            modelId: previous,
            modelsRoot: storageRoot
        )
        if FileManager.default.fileExists(atPath: current.path),
           !Self.isModelAvailable(kind: kind, modelId: previous, modelsRoot: storageRoot) {
            pendingLegacyCleanup.insert(current)
        }
    }

    nonisolated private static func directorySizeBytes(_ directory: URL) -> Int64 {
        guard FileManager.default.fileExists(atPath: directory.path) else { return 0 }
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true, let size = values?.fileSize else { continue }
            total = addingBytes(total, Int64(size))
        }
        return total
    }

    nonisolated private static func availableStorageCapacity(at directory: URL) throws -> Int64 {
        let values = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let capacity = values.volumeAvailableCapacityForImportantUsage,
              capacity >= 0 else {
            throw MLXModelDownloadError.insufficientFreeSpace
        }
        return capacity
    }

    func refreshStorageUsage() {
        guard !operationState.isShutdown else { return }
        storageTask?.cancel()
        let operationID = UUID()
        storageOperationID = operationID
        let modelDir = modelDirectory
        let rootDir = storageRoot
        storageTask = Task.detached { [weak self] in
            let modelBytes = Self.directorySizeBytes(modelDir)
            let rootBytes = Self.directorySizeBytes(rootDir)
            guard let self, !Task.isCancelled else { return }
            await MainActor.run {
                guard self.storageOperationID == operationID,
                      self.modelDirectory == modelDir else { return }
                self.localStorageBytes = modelBytes
                self.totalStorageBytes = rootBytes
            }
        }
    }

    func refreshRepoSize() {
        guard !operationState.isShutdown else { return }
        let modelId = normalizedModelId
        repoSizeBytes = MLXModelCatalog.downloadManifest(for: modelId, kind: kind)?.expectedBytes
    }

    private func resolveDownloadItems(context: DownloadContext) throws -> [DownloadItem] {
        try context.manifest.files.map { file in
            guard let url = URL(string: file.sourceURL) else {
                throw MLXModelDownloadError.invalidManifest
            }
            return DownloadItem(
                url: url,
                destination: context.stagingDirectory.appendingPathComponent(file.localFilename),
                expectedBytes: file.expectedBytes,
                sha256: file.sha256
            )
        }
    }

    private func download(_ item: DownloadItem, operationID: UUID) async throws {
        guard let session else { throw CancellationError() }
        let task = session.downloadTask(with: item.url)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            guard operationState.beginTask(
                operationID: operationID,
                taskIdentifier: task.taskIdentifier
            ) else {
                continuation.resume(throwing: CancellationError())
                return
            }
            activeFile = ActiveFileDownload(task: task, item: item, continuation: continuation)
            task.resume()
        }
    }

    func cancelActiveDownload() {
        guard let context = activeContext else { return }
        let operationID: UUID
        switch operationState.phase {
        case .idle, .shutdown:
            activeContext = nil
            return
        case .resolving(let id), .downloading(let id, _):
            operationID = id
        }

        guard operationState.cancel(operationID: operationID) else { return }
        activeContext = nil
        try? FileManager.default.removeItem(at: context.stagingDirectory)
        if let activeFile {
            self.activeFile = nil
            activeFile.continuation.resume(throwing: CancellationError())
            activeFile.task.cancel()
        }
        logger.info("Cancelled MLX model download for \(context.modelID)")
    }

    func shutdown() {
        guard !operationState.isShutdown else { return }
        cancelActiveDownload()
        operationState.shutdown()
        statusTask?.cancel()
        statusTask = nil
        statusOperationID = nil
        storageTask?.cancel()
        storageTask = nil
        storageOperationID = nil
        state = .idle
        if let session {
            self.session = nil
            sessionLifecycle.invalidate(session)
        }
    }

    func completeActiveFile(
        taskIdentifier: Int,
        result: Result<Void, Error>
    ) {
        guard operationState.accepts(taskIdentifier: taskIdentifier),
              let activeFile,
              activeFile.task.taskIdentifier == taskIdentifier else { return }

        self.activeFile = nil
        operationState.finishTask(taskIdentifier: taskIdentifier)
        activeFile.continuation.resume(with: result)
    }

    nonisolated static func addingBytes(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int64.max : sum
    }

    func updateProgress(currentBytes: Int64, currentTotalBytes: Int64) {
        currentFileBytes = currentBytes
        let totalDownloaded = Self.addingBytes(completedBytes, currentBytes)

        let fraction: Double
        let totalBytes: Int64
        if expectedTotalBytes > 0 {
            fraction = Double(totalDownloaded) / Double(expectedTotalBytes)
            totalBytes = expectedTotalBytes
        } else if currentTotalBytes > 0 {
            fraction = Double(currentBytes) / Double(currentTotalBytes)
            totalBytes = currentTotalBytes
        } else {
            fraction = 0
            totalBytes = 0
        }

        var eta: Int?
        if let startTime = downloadStartTime, totalDownloaded > 0 {
            let elapsed = Date().timeIntervalSince(startTime)
            let bytesPerSecond = Double(totalDownloaded) / elapsed
            if bytesPerSecond > 0 {
                let remainingBytes = max(totalBytes - min(totalDownloaded, totalBytes), 0)
                let seconds = Double(remainingBytes) / bytesPerSecond
                if seconds.isFinite {
                    eta = seconds >= Double(Int.max) ? Int.max : Int(seconds)
                }
            }
        }

        state = .downloading(DownloadProgress(
            fraction: min(max(fraction, 0), 1),
            bytesDownloaded: totalDownloaded,
            totalBytes: totalBytes,
            estimatedSecondsRemaining: eta
        ))
    }
}
