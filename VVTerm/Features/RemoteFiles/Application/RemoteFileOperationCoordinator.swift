import Combine
import Foundation

/// Owns asynchronous operations for one Remote Files tab.
@MainActor
final class RemoteFileOperationCoordinator: ObservableObject {
    enum PreparedFilePurpose: Hashable {
        case downloadExport
        case share
    }

    struct PreparedFile: Identifiable {
        let id: UUID
        let purpose: PreparedFilePurpose
        let url: URL
        let filename: String
    }

    enum Kind: Equatable {
        case upload
        case transfer
    }

    enum Phase: Equatable {
        case running(message: String, completedUnitCount: Int?, totalUnitCount: Int?)
        case awaitingSecurityApproval(message: String)
        case succeeded(message: String)
        case failed(message: String)
    }

    struct Completion: Equatable {
        let fileURL: URL?
        let fileName: String?
        let filePath: String?

        init(fileURL: URL? = nil, fileName: String? = nil, filePath: String? = nil) {
            self.fileURL = fileURL
            self.fileName = fileName
            self.filePath = filePath
        }
    }

    struct Operation: Identifiable, Equatable {
        let id: UUID
        let kind: Kind
        let title: String
        var phase: Phase
        var completion: Completion?
    }

    typealias ProgressHandler = @MainActor @Sendable (RemoteFileBrowserStore.TransferProgress) -> Void
    typealias TransferOperation = @MainActor (@escaping ProgressHandler) async throws -> Void

    private struct PreparedFileRecord {
        let file: PreparedFile
        let cleanup: @MainActor () -> Void
    }

    struct PendingApproval {
        let taskID: UUID?
        let visibleOperationID: UUID?
        let request: ServerSecurityApprovalRequest
        let retry: @MainActor () -> Void
        let cancellation: @MainActor () -> Void
        let approvalFailure: @MainActor (Error) -> Void
    }

    @Published var operations: [Operation] = []
    @Published var pendingApproval: PendingApproval?

    var serverID: UUID { server.id }
    let server: Server
    let securityApprovalActions: RemoteFileSecurityApprovalActions
    var tasksByID: [UUID: Task<Void, Never>] = [:]
    var dismissalTasksByID: [UUID: Task<Void, Never>] = [:]
    private var preparedFilesByID: [UUID: PreparedFileRecord] = [:]
    private var latestPreparedFileRequestByPurpose: [PreparedFilePurpose: UUID] = [:]

    var securityApprovalRequest: ServerSecurityApprovalRequest? {
        pendingApproval?.request
    }

    init(server: Server, securityApprovalActions: RemoteFileSecurityApprovalActions) {
        self.server = server
        self.securityApprovalActions = securityApprovalActions
    }

    @discardableResult
    func start(
        id: UUID = UUID(),
        kind: Kind,
        title: String,
        initialMessage: String,
        successMessage: String,
        completion: Completion = Completion(),
        keepsSuccessVisible: Bool = false,
        onSuccess: (@MainActor () -> Void)? = nil,
        operation: @escaping TransferOperation
    ) -> UUID {
        setOperation(Operation(
            id: id,
            kind: kind,
            title: title,
            phase: .running(
                message: initialMessage,
                completedUnitCount: nil,
                totalUnitCount: nil
            ),
            completion: nil
        ))
        launchTransfer(
            id: id,
            kind: kind,
            title: title,
            successMessage: successMessage,
            completion: completion,
            keepsSuccessVisible: keepsSuccessVisible,
            onSuccess: onSuccess,
            allowsSecurityRetry: true,
            operation: operation
        )
        return id
    }

    @discardableResult
    func run<Result>(
        operation: @escaping @MainActor () async throws -> Result,
        onSuccess: @escaping @MainActor (Result) -> Void,
        onFailure: @escaping @MainActor (Error) -> Void
    ) -> UUID {
        let id = UUID()
        launchOperation(
            id: id,
            allowsSecurityRetry: true,
            operation: operation,
            onSuccess: onSuccess,
            onFailure: onFailure
        )
        return id
    }

    @discardableResult
    func requestSecurityApproval(
        for error: Error,
        retry: @escaping @MainActor () -> Void,
        onCancellation: @escaping @MainActor () -> Void = {}
    ) -> Bool {
        beginSecurityApprovalIfNeeded(
            for: error,
            taskID: nil,
            retry: retry,
            onCancellation: onCancellation
        )
    }

    func contains(_ id: UUID) -> Bool {
        tasksByID[id] != nil || operations.contains { $0.id == id }
    }

    func cancel(_ id: UUID) {
        tasksByID.removeValue(forKey: id)?.cancel()
        dismissalTasksByID.removeValue(forKey: id)?.cancel()
        if pendingApproval?.taskID == id {
            rejectPendingApproval()
            clearPendingApproval()
        }
        removeOperation(id)
    }

    func dismiss(_ id: UUID) {
        guard tasksByID[id] == nil else { return }
        dismissalTasksByID.removeValue(forKey: id)?.cancel()
        removeOperation(id)
    }

    func releasePreparedFile(_ id: UUID) {
        guard let record = preparedFilesByID.removeValue(forKey: id) else { return }
        if latestPreparedFileRequestByPurpose[record.file.purpose] == id {
            latestPreparedFileRequestByPurpose[record.file.purpose] = nil
        }
        record.cleanup()
    }

    func beginPreparedFileRequest(_ id: UUID, purpose: PreparedFilePurpose) {
        if let previousID = latestPreparedFileRequestByPurpose[purpose], previousID != id {
            cancel(previousID)
            releasePreparedFile(previousID)
        }
        latestPreparedFileRequestByPurpose[purpose] = id
    }

    func publishPreparedFile(
        _ file: PreparedFile,
        cleanup: @escaping @MainActor () -> Void,
        onPrepared: @escaping @MainActor (PreparedFile) -> Void
    ) {
        guard latestPreparedFileRequestByPurpose[file.purpose] == file.id else {
            cleanup()
            return
        }
        preparedFilesByID[file.id] = PreparedFileRecord(file: file, cleanup: cleanup)
        onPrepared(file)
    }

    func approveSecurityRequest() -> Error? {
        guard let pendingApproval else { return nil }
        guard securityApprovalActions.approve(pendingApproval.request) else {
            if let operationID = pendingApproval.visibleOperationID {
                fail(operationID, message: ServerSecurityApprovalError.expired.localizedDescription)
            }
            pendingApproval.approvalFailure(ServerSecurityApprovalError.expired)
            let error: Error? = pendingApproval.taskID == nil
                ? ServerSecurityApprovalError.expired
                : nil
            clearPendingApproval()
            return error
        }
        let retry = pendingApproval.retry
        clearPendingApproval()
        retry()
        return nil
    }

    func cancelSecurityRequest() -> Error? {
        guard let pendingApproval else { return nil }
        rejectPendingApproval()
        if let operationID = pendingApproval.visibleOperationID {
            fail(operationID, message: ServerSecurityApprovalError.cancelled.localizedDescription)
        }
        let error: Error? = pendingApproval.taskID == nil
            ? ServerSecurityApprovalError.cancelled
            : nil
        let cancellation = pendingApproval.cancellation
        clearPendingApproval()
        cancellation()
        return error
    }

    func cancelAll() {
        let tasks = Array(tasksByID.values) + Array(dismissalTasksByID.values)
        tasksByID.removeAll(keepingCapacity: false)
        dismissalTasksByID.removeAll(keepingCapacity: false)
        tasks.forEach { $0.cancel() }
        let preparedFiles = Array(preparedFilesByID.values)
        preparedFilesByID.removeAll(keepingCapacity: false)
        latestPreparedFileRequestByPurpose.removeAll(keepingCapacity: false)
        preparedFiles.forEach { $0.cleanup() }
        rejectPendingApproval()
        clearPendingApproval()
        operations.removeAll(keepingCapacity: false)
    }

    isolated deinit {
        tasksByID.values.forEach { $0.cancel() }
        dismissalTasksByID.values.forEach { $0.cancel() }
    }
}
