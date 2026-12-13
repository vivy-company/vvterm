import SwiftUI
import UniformTypeIdentifiers

extension RemoteFileBrowserScreen {
    func beginUpload(to remotePath: String) {
        platformBeginUpload(to: remotePath)
    }

    func beginDownload(_ entry: RemoteFileEntry) {
        guard entry.type != .directory else { return }
        platformBeginDownload(entry)
    }

    func beginShare(_ entry: RemoteFileEntry) {
        guard entry.type != .directory else { return }

        cleanupShareItem()

        operationCoordinator.prepareFile(
            entry,
            purpose: .share,
            browser: browser,
            tab: fileTab,
            server: server
        ) { file in
            presentation = .share(RemoteFileShareItem(
                id: file.id,
                sourceURL: file.url,
                title: file.filename
            ))
        }
    }

    func beginCreateFolder(in remotePath: String) {
        platformBeginCreateFolder(in: remotePath)
    }

    func beginRename(_ entry: RemoteFileEntry) {
        platformBeginRename(entry)
    }

    func beginMove(_ entry: RemoteFileEntry) {
        presentation = .move(.init(
            entry: entry,
            destinationDirectory: RemoteFilePath.parent(of: entry.path)
        ))
    }

    func beginEditPermissions(_ entry: RemoteFileEntry) {
        guard canEditPermissions(for: entry), let permissions = entry.permissions else { return }
        presentation = .permissions(.init(
            entry: entry,
            permissions: RemoteFilePermissionDraft(accessBits: permissions),
            originalAccessBits: permissions & 0o777,
            preservedBits: entry.specialPermissionBits,
            fileTypeBits: permissions & UInt32(LIBSSH2_SFTP_S_IFMT)
        ))
    }

    func canEditPermissions(for entry: RemoteFileEntry) -> Bool {
        guard entry.permissions != nil else { return false }
        switch entry.type {
        case .symlink:
            return false
        case .file, .directory, .other:
            return true
        }
    }

    func previewEntry(_ entry: RemoteFileEntry) {
        Task {
            await browser.activate(entry, in: fileTab, server: server)
            await platformDidActivatePreviewEntry(entry)
        }
    }

    func handleUploadSelection(_ result: Result<[URL], Error>, toPresentedDestination destinationPath: String) {
        if case .upload(let currentDestination) = presentation,
           currentDestination == destinationPath {
            dismissPresentation()
        }
        // The native picker can return its result after SwiftUI clears the sheet.
        handleUploadSelection(result, to: destinationPath)
    }

    func handleUploadSelection(_ result: Result<[URL], Error>, to destinationPath: String) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            beginUploadFlow(
                urls: urls,
                to: destinationPath,
                initialMessage: String(localized: "Preparing files for upload.")
            )
        case .failure(let error):
            presentOperationError(error)
        }
    }

    func handleDownloadExportCompletion(_ result: Result<URL, Error>) {
        guard case .downloadExport(let export) = presentation else { return }
        let transferID = export.transferID
        let noticeID = transferID.uuidString
        operationCoordinator.dismiss(transferID)

        switch result {
        case .success:
            cleanupDownloadExport()
            noticeHost.show(
                NoticeItem(
                    id: noticeID,
                    lane: .bottomOperation,
                    level: .success,
                    leading: .icon("checkmark.circle.fill"),
                    title: String(localized: "Downloading"),
                    message: String(localized: "Export complete."),
                    lifetime: .autoDismiss(.seconds(2))
                )
            )
        case .failure(let error):
            let nsError = error as NSError
            if nsError.code == NSUserCancelledError {
                handleDownloadExportCancellation()
            } else {
                cleanupDownloadExport()
                noticeHost.show(
                    NoticeItem(
                        id: noticeID,
                        lane: .bottomOperation,
                        level: .error,
                        leading: .icon("xmark.octagon.fill"),
                        title: String(localized: "Downloading"),
                        message: remoteOperationErrorMessage(for: error),
                        dismissAction: { noticeHost.dismiss(id: noticeID) }
                    )
                )
            }
        }

    }

    func handleDownloadExportCancellation() {
        guard case .downloadExport(let export) = presentation else { return }
        cleanupDownloadExport()
        operationCoordinator.dismiss(export.transferID)
    }

    func beginUploadFlow(urls: [URL], to destinationPath: String, initialMessage: String) {
        operationCoordinator.upload(
            urls: urls,
            to: destinationPath,
            initialMessage: initialMessage,
            browser: browser,
            tab: fileTab,
            server: server
        )
    }

    func handleCurrentDirectoryDrop(_ providers: [NSItemProvider], to destinationPath: String) -> Bool {
        RemoteFileItemProviderAdapter.acceptsRemoteItems(providers)
            ? handleRemoteDrop(providers, to: destinationPath)
            : handleLocalDrop(providers, to: destinationPath)
    }

    func handleLocalDrop(_ providers: [NSItemProvider], to destinationPath: String) -> Bool {
        guard RemoteFileItemProviderAdapter.acceptsLocalItems(providers) else { return false }
        RemoteFileItemProviderAdapter.loadLocalItems(from: providers) { result in
            switch result {
            case .success(let urls):
                if !urls.isEmpty {
                    beginUploadFlow(
                        urls: urls,
                        to: destinationPath,
                        initialMessage: String(localized: "Preparing dropped files.")
                    )
                }
            case .failure(let error):
                presentOperationError(error)
            }
        }
        return true
    }

    func handleRemoteDrop(_ providers: [NSItemProvider], to destinationPath: String) -> Bool {
        guard RemoteFileItemProviderAdapter.acceptsRemoteItems(providers) else { return false }

        operationCoordinator.transferDroppedItems(
            to: destinationPath,
            browser: browser,
            tab: fileTab,
            server: server
        ) {
            try await RemoteFileItemProviderAdapter.loadRemotePayloads(from: providers)
        }

        return true
    }

    func handleFolderDrop(_ providers: [NSItemProvider], to entry: RemoteFileEntry) -> Bool {
        guard entry.type == .directory else { return false }
        return handleCurrentDirectoryDrop(providers, to: entry.path)
    }

    func dragItemProvider(for entry: RemoteFileEntry) -> NSItemProvider {
        RemoteFileItemProviderAdapter.makeProvider(
            payload: RemoteFileDragPayload(serverId: server.id, entries: [entry]),
            entry: entry
        ) { entry in
            try await browser.prepareDragExport(for: entry, server: server)
        }
    }
}
