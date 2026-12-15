import Foundation
import Combine
import os.log

enum MLXModelKind: String, CaseIterable, Identifiable {
    case whisper
    case parakeetTDT

    nonisolated var id: String { rawValue }

    nonisolated var displayName: String {
        switch self {
        case .whisper:
            return String(localized: "MLX Whisper")
        case .parakeetTDT:
            return String(localized: "MLX Parakeet")
        }
    }

    nonisolated var folderName: String {
        switch self {
        case .whisper:
            return "whisper"
        case .parakeetTDT:
            return "parakeet-tdt"
        }
    }
}

nonisolated struct MLXDownloadOperationState: Equatable, Sendable {
    nonisolated enum Phase: Equatable, Sendable {
        case idle
        case resolving(operationID: UUID)
        case downloading(operationID: UUID, taskIdentifier: Int)
        case shutdown
    }

    private(set) var phase: Phase = .idle

    mutating func start() -> UUID? {
        guard phase == .idle else { return nil }
        let operationID = UUID()
        phase = .resolving(operationID: operationID)
        return operationID
    }

    mutating func beginTask(operationID: UUID, taskIdentifier: Int) -> Bool {
        guard phase == .resolving(operationID: operationID) else { return false }
        phase = .downloading(operationID: operationID, taskIdentifier: taskIdentifier)
        return true
    }

    func accepts(taskIdentifier: Int) -> Bool {
        guard case .downloading(_, let activeTaskIdentifier) = phase else { return false }
        return activeTaskIdentifier == taskIdentifier
    }

    @discardableResult
    mutating func finishTask(taskIdentifier: Int) -> Bool {
        guard case .downloading(let operationID, let activeTaskIdentifier) = phase,
              activeTaskIdentifier == taskIdentifier else { return false }
        phase = .resolving(operationID: operationID)
        return true
    }

    @discardableResult
    mutating func finish(operationID: UUID) -> Bool {
        guard phase == .resolving(operationID: operationID) else { return false }
        phase = .idle
        return true
    }

    @discardableResult
    mutating func cancel(operationID: UUID) -> Bool {
        let activeOperationID: UUID
        switch phase {
        case .idle, .shutdown:
            return false
        case .resolving(let operationID), .downloading(let operationID, _):
            activeOperationID = operationID
        }
        guard activeOperationID == operationID else { return false }
        phase = .idle
        return true
    }

    func isActive(operationID: UUID) -> Bool {
        switch phase {
        case .idle, .shutdown:
            return false
        case .resolving(let activeOperationID), .downloading(let activeOperationID, _):
            return activeOperationID == operationID
        }
    }

    mutating func shutdown() {
        phase = .shutdown
    }

    var isShutdown: Bool {
        phase == .shutdown
    }
}

@MainActor
struct MLXModelSessionLifecycle {
    let configuration: URLSessionConfiguration
    let invalidate: @MainActor (URLSession) -> Void

    static var live: Self {
        MLXModelSessionLifecycle(
            configuration: .default,
            invalidate: { $0.invalidateAndCancel() }
        )
    }
}

nonisolated struct MLXModelManagerOperations: Sendable {
    let adoptLegacyDownload: @Sendable (
        _ root: URL,
        _ kind: MLXModelKind,
        _ modelID: String
    ) async -> MLXLegacyModelAdoptionResult

    static let live = MLXModelManagerOperations(
        adoptLegacyDownload: { root, kind, modelID in
            MLXModelLegacyAdopter.adoptIfPossible(
                root: root,
                kind: kind,
                modelID: modelID
            )
        }
    )
}

@MainActor
final class MLXModelManager: NSObject, ObservableObject, @preconcurrency URLSessionDownloadDelegate {
    struct DownloadProgress: Equatable {
        var fraction: Double
        var bytesDownloaded: Int64
        var totalBytes: Int64
        var estimatedSecondsRemaining: Int?
    }

    enum DownloadState: Equatable {
        case idle
        case checkingLegacyDownload
        case downloading(DownloadProgress)
        case ready
        case updateRequired
        case failed(String)
    }

    @Published var state: DownloadState = .idle
    @Published var localStorageBytes: Int64 = 0
    @Published var totalStorageBytes: Int64 = 0
    @Published var repoSizeBytes: Int64?
    let kind: MLXModelKind

    var modelId: String { selectedModelID() }

    let logger = Logger.settings
    private let selectedModelID: @MainActor () -> String
    let storageRoot: URL
    let sessionLifecycle: MLXModelSessionLifecycle
    private let operations: MLXModelManagerOperations
    var session: URLSession?
    var operationState = MLXDownloadOperationState()
    var activeContext: DownloadContext?
    var activeFile: ActiveFileDownload?
    var completedBytes: Int64 = 0
    var currentFileBytes: Int64 = 0
    var expectedTotalBytes: Int64 = 0
    var downloadStartTime: Date?
    var storageTask: Task<Void, Never>?
    var storageOperationID: UUID?
    var statusTask: Task<Void, Never>?
    var statusOperationID: UUID?
    var pendingLegacyCleanup: Set<URL> = []

    init(
        kind: MLXModelKind,
        selectedModelID: @escaping @MainActor () -> String,
        storageRoot: URL,
        sessionLifecycle: MLXModelSessionLifecycle,
        operations: MLXModelManagerOperations
    ) {
        self.kind = kind
        self.selectedModelID = selectedModelID
        self.storageRoot = storageRoot
        self.sessionLifecycle = sessionLifecycle
        self.operations = operations
        super.init()
        session = URLSession(
            configuration: sessionLifecycle.configuration,
            delegate: self,
            delegateQueue: .main
        )
    }

    isolated deinit {
        if let session {
            sessionLifecycle.invalidate(session)
        }
    }

    nonisolated struct DownloadItem: Sendable {
        let url: URL
        let destination: URL
        let expectedBytes: Int64
        let sha256: String

        @concurrent
        func verify() async throws {
            try MLXModelFileVerifier.verify(destination, expectedBytes: expectedBytes, sha256: sha256)
        }
    }

    struct DownloadContext {
        let modelID: String
        let manifest: MLXModelDownloadManifest
        let finalDirectory: URL
        let stagingDirectory: URL
    }

    struct ActiveFileDownload {
        let task: URLSessionDownloadTask
        let item: DownloadItem
        let continuation: CheckedContinuation<Void, Error>
    }

    var modelDirectory: URL {
        Self.modelDirectory(
            for: kind,
            modelId: normalizedModelId,
            modelsRoot: storageRoot
        )
    }

    nonisolated static var modelsRoot: URL {
        #if os(iOS)
        // On iOS, use the app's documents directory
        let documentsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return documentsDir
            .appendingPathComponent("vvterm", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
        #else
        // On macOS App Store builds, keep models inside the sandbox container.
        let appSupportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupportDir
            .appendingPathComponent("VVTerm", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
        #endif
    }

    var isModelAvailable: Bool {
        Self.isModelAvailable(
            kind: kind,
            modelId: normalizedModelId,
            modelsRoot: storageRoot
        )
    }

    func refreshStatus() {
        guard !operationState.isShutdown else { return }
        if isModelAvailable {
            statusTask?.cancel()
            state = .ready
        } else if case .downloading = state {
            return
        } else {
            refreshLegacyDownloadStatus()
        }
        refreshStorageUsage()
        refreshRepoSize()
    }

    private func refreshLegacyDownloadStatus() {
        statusTask?.cancel()
        let operationID = UUID()
        statusOperationID = operationID
        let root = storageRoot
        let kind = kind
        let modelID = normalizedModelId

        if case .unsupported = MLXModelLegacyMigration.resolveModelID(modelID, kind: kind) {
            state = .updateRequired
            return
        }

        state = .checkingLegacyDownload
        let operations = operations
        statusTask = Task.detached { [weak self, operations] in
            let result = await operations.adoptLegacyDownload(root, kind, modelID)
            guard let self, !Task.isCancelled else { return }
            await MainActor.run {
                guard self.statusOperationID == operationID,
                      self.normalizedModelId == modelID else {
                    return
                }
                switch result {
                case .adopted:
                    self.state = .ready
                case .noLegacyDownload:
                    self.state = .idle
                case .updateRequired:
                    self.state = .updateRequired
                }
                self.refreshStorageUsage()
            }
        }
    }

    func removeModel() {
        guard !operationState.isShutdown else { return }
        cancelActiveDownload()
        statusTask?.cancel()
        do {
            if FileManager.default.fileExists(atPath: modelDirectory.path) {
                try FileManager.default.removeItem(at: modelDirectory)
            }
            state = .idle
            refreshStorageUsage()
        } catch {
            logger.error("Failed to remove MLX model: \(error.localizedDescription)")
            state = .failed(String(localized: "Failed to remove model"))
        }
    }

    func removeIncompatibleDownload() {
        guard !operationState.isShutdown else { return }
        cancelActiveDownload()
        statusTask?.cancel()
        do {
            try MLXModelLegacyAdopter.removeIncompatibleDownloads(
                root: storageRoot,
                kind: kind,
                modelID: normalizedModelId
            )
            pendingLegacyCleanup.removeAll()
            state = .idle
            refreshStorageUsage()
        } catch {
            logger.error("Failed to remove incompatible MLX model: \(error.localizedDescription)")
            state = .failed(String(localized: "Failed to remove model"))
        }
    }

    func clearAllStorage() {
        guard FileManager.default.fileExists(atPath: storageRoot.path) else { return }
        try? FileManager.default.removeItem(at: storageRoot)
    }
}
