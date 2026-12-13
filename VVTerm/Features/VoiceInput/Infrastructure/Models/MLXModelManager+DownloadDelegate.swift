import Foundation

extension MLXModelManager {
    @MainActor
    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard operationState.accepts(taskIdentifier: downloadTask.taskIdentifier),
              let activeFile,
              activeFile.task.taskIdentifier == downloadTask.taskIdentifier else { return }
        let item = activeFile.item
        if let response = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(response.statusCode) {
            let status = response.statusCode
            completeActiveFile(taskIdentifier: downloadTask.taskIdentifier, result: .failure(NSError(
                domain: "MLXModelManager",
                code: status,
                userInfo: [NSLocalizedDescriptionKey: "Download failed with status \(status)"]
            )))
            return
        }
        if let response = downloadTask.response,
           response.expectedContentLength > 0,
           response.expectedContentLength != item.expectedBytes {
            completeActiveFile(
                taskIdentifier: downloadTask.taskIdentifier,
                result: .failure(MLXModelDownloadError.unexpectedResponseSize)
            )
            return
        }
        do {
            try MLXModelFileVerifier.verify(
                location,
                expectedBytes: item.expectedBytes,
                sha256: item.sha256
            )
            if FileManager.default.fileExists(atPath: item.destination.path) {
                try FileManager.default.removeItem(at: item.destination)
            }
            try FileManager.default.moveItem(at: location, to: item.destination)
            completeActiveFile(taskIdentifier: downloadTask.taskIdentifier, result: .success(item.destination))
        } catch {
            completeActiveFile(taskIdentifier: downloadTask.taskIdentifier, result: .failure(error))
        }
    }

    @MainActor
    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard operationState.accepts(taskIdentifier: downloadTask.taskIdentifier),
              let activeFile,
              activeFile.task.taskIdentifier == downloadTask.taskIdentifier else { return }
        if totalBytesWritten > activeFile.item.expectedBytes
            || (totalBytesExpectedToWrite > 0
                && totalBytesExpectedToWrite != activeFile.item.expectedBytes) {
            activeFile.task.cancel()
            completeActiveFile(
                taskIdentifier: downloadTask.taskIdentifier,
                result: .failure(MLXModelDownloadError.unexpectedResponseSize)
            )
            return
        }
        updateProgress(currentBytes: totalBytesWritten, currentTotalBytes: totalBytesExpectedToWrite)
    }

    @MainActor
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        completeActiveFile(taskIdentifier: task.taskIdentifier, result: .failure(error))
    }
}
