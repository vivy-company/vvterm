import Combine
import Foundation

extension RemoteFileOperationCoordinator {
    func launchTransfer(
        id: UUID,
        kind: Kind,
        title: String,
        successMessage: String,
        completion: Completion,
        keepsSuccessVisible: Bool,
        onSuccess: (@MainActor () -> Void)?,
        allowsSecurityRetry: Bool,
        operation: @escaping TransferOperation
    ) {
        tasksByID[id]?.cancel()
        tasksByID[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await operation { [weak self] progress in
                    self?.report(progress, for: id)
                }
                try Task.checkCancellation()
                tasksByID[id] = nil
                setOperation(Operation(
                    id: id,
                    kind: kind,
                    title: title,
                    phase: .succeeded(message: successMessage),
                    completion: completion
                ))
                onSuccess?()
                if !keepsSuccessVisible { scheduleDismissal(for: id) }
            } catch is CancellationError {
                tasksByID[id] = nil
                removeOperation(id)
            } catch {
                tasksByID[id] = nil
                if allowsSecurityRetry,
                   beginSecurityApprovalIfNeeded(
                       for: error,
                       taskID: id,
                       visibleOperationID: id,
                       retry: { [weak self] in
                           self?.launchTransfer(
                               id: id,
                               kind: kind,
                               title: title,
                               successMessage: successMessage,
                               completion: completion,
                               keepsSuccessVisible: keepsSuccessVisible,
                               onSuccess: onSuccess,
                               allowsSecurityRetry: false,
                               operation: operation
                           )
                       }
                   ) {
                    setAwaitingApproval(id)
                    return
                }
                fail(id, message: errorMessage(for: error, allowsSecurityRetry: allowsSecurityRetry))
            }
        }
    }

    func launchOperation<Result>(
        id: UUID,
        allowsSecurityRetry: Bool,
        operation: @escaping @MainActor () async throws -> Result,
        onSuccess: @escaping @MainActor (Result) -> Void,
        onFailure: @escaping @MainActor (Error) -> Void
    ) {
        tasksByID[id]?.cancel()
        tasksByID[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await operation()
                try Task.checkCancellation()
                tasksByID[id] = nil
                onSuccess(result)
            } catch is CancellationError {
                tasksByID[id] = nil
            } catch {
                tasksByID[id] = nil
                if allowsSecurityRetry,
                   beginSecurityApprovalIfNeeded(
                       for: error,
                       taskID: id,
                       retry: { [weak self] in
                           self?.launchOperation(
                               id: id,
                               allowsSecurityRetry: false,
                               operation: operation,
                               onSuccess: onSuccess,
                               onFailure: onFailure
                           )
                       },
                       onCancellation: { onFailure(ServerSecurityApprovalError.cancelled) },
                       onApprovalFailure: onFailure
                   ) {
                    return
                }
                onFailure(
                    !allowsSecurityRetry && RemoteFileBrowserError.map(error) == .hostKeyApprovalRequired
                        ? ServerSecurityApprovalError.unavailable
                        : error
                )
            }
        }
    }

    private func report(_ progress: RemoteFileBrowserStore.TransferProgress, for id: UUID) {
        guard var current = operations.first(where: { $0.id == id }) else { return }
        let itemName = progress.currentItemName.isEmpty ? String(localized: "item") : progress.currentItemName
        let message: String
        if current.kind == .upload, progress.completedUnitCount == 0 {
            message = String(format: String(localized: "Uploading %@"), itemName)
        } else {
            message = String(
                format: String(localized: "%lld of %lld: %@"),
                Int64(progress.completedUnitCount),
                Int64(progress.totalUnitCount),
                itemName
            )
        }
        current.phase = .running(
            message: message,
            completedUnitCount: progress.completedUnitCount,
            totalUnitCount: progress.totalUnitCount
        )
        setOperation(current)
    }

    func beginSecurityApprovalIfNeeded(
        for error: Error,
        taskID: UUID?,
        visibleOperationID: UUID? = nil,
        retry: @escaping @MainActor () -> Void,
        onCancellation: @escaping @MainActor () -> Void = {},
        onApprovalFailure: @escaping @MainActor (Error) -> Void = { _ in }
    ) -> Bool {
        guard pendingApproval == nil,
              let request = securityApprovalActions.pendingRequest(error, server)
        else { return false }
        pendingApproval = PendingApproval(
            taskID: taskID,
            visibleOperationID: visibleOperationID,
            request: request,
            retry: retry,
            cancellation: onCancellation,
            approvalFailure: onApprovalFailure
        )
        return true
    }

    private func setAwaitingApproval(_ id: UUID) {
        guard var current = operations.first(where: { $0.id == id }) else { return }
        current.phase = .awaitingSecurityApproval(
            message: String(localized: "Approve the server identity to continue.")
        )
        setOperation(current)
    }

    func fail(_ id: UUID, message: String) {
        guard var current = operations.first(where: { $0.id == id }) else { return }
        current.phase = .failed(message: message)
        setOperation(current)
    }

    private func errorMessage(for error: Error, allowsSecurityRetry: Bool) -> String {
        let mapped = RemoteFileBrowserError.map(error)
        if !allowsSecurityRetry, mapped == .hostKeyApprovalRequired {
            return ServerSecurityApprovalError.unavailable.localizedDescription
        }
        return mapped.errorDescription ?? error.localizedDescription
    }

    func setOperation(_ operation: Operation) {
        if let index = operations.firstIndex(where: { $0.id == operation.id }) {
            guard operations[index] != operation else { return }
            operations[index] = operation
        } else {
            operations.append(operation)
        }
    }

    func removeOperation(_ id: UUID) {
        operations.removeAll { $0.id == id }
    }

    private func scheduleDismissal(for id: UUID) {
        dismissalTasksByID[id]?.cancel()
        dismissalTasksByID[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.dismissalTasksByID[id] = nil
            self?.removeOperation(id)
        }
    }

    func rejectPendingApproval() {
        guard let request = pendingApproval?.request else { return }
        securityApprovalActions.reject(request)
    }

    func clearPendingApproval() {
        pendingApproval = nil
    }
}
