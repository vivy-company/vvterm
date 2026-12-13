import SwiftUI
import UniformTypeIdentifiers

extension RemoteFileBrowserScreen {
    func transferProgress(
        completedUnitCount: Int?,
        totalUnitCount: Int?
    ) -> NoticeProgress? {
        guard let completedUnitCount, let totalUnitCount else { return nil }
        return NoticeProgress(
            completedUnitCount: completedUnitCount,
            totalUnitCount: totalUnitCount
        )
    }

    func transferDetail(fileName: String?, filePath: String?) -> String? {
        if let filePath, !filePath.isEmpty {
            return filePath
        }

        if let fileName, !fileName.isEmpty {
            return fileName
        }

        return nil
    }

    func transferCompletionAction(fileURL: URL?) -> NoticeAction? {
        platformTransferCompletionAction(fileURL: fileURL)
    }

    var operationNotices: [NoticeItem] {
        operationCoordinator.operations.map { operation in
            let message: String
            let level: NoticeLevel
            let leading: NoticeLeading
            let progress: NoticeProgress?
            let dismissAction: (() -> Void)?

            switch operation.phase {
            case .running(let currentMessage, let completed, let total):
                message = currentMessage
                level = .info
                leading = .activity
                progress = transferProgress(
                    completedUnitCount: completed,
                    totalUnitCount: total
                )
                dismissAction = { requestTransferCancellation(id: operation.id) }
            case .awaitingSecurityApproval(let currentMessage):
                message = currentMessage
                level = .warning
                leading = .icon("lock.shield.fill")
                progress = nil
                dismissAction = { requestTransferCancellation(id: operation.id) }
            case .succeeded(let currentMessage):
                message = currentMessage
                level = .success
                leading = .icon("checkmark.circle.fill")
                progress = nil
                dismissAction = { operationCoordinator.dismiss(operation.id) }
            case .failed(let currentMessage):
                message = currentMessage
                level = .error
                leading = .icon("xmark.octagon.fill")
                progress = nil
                dismissAction = { operationCoordinator.dismiss(operation.id) }
            }

            return NoticeItem(
                id: operation.id.uuidString,
                lane: .bottomOperation,
                level: level,
                leading: leading,
                title: operation.title,
                message: message,
                detail: transferDetail(
                    fileName: operation.completion?.fileName,
                    filePath: operation.completion?.filePath
                ),
                progress: progress,
                action: transferCompletionAction(fileURL: operation.completion?.fileURL),
                dismissAction: dismissAction
            )
        }
    }

    @MainActor
    func requestTransferCancellation(id: UUID) {
        guard let operation = operationCoordinator.operations.first(where: { $0.id == id }) else {
            return
        }
        presentation = .transferCancellation(RemoteFileTransferCancellationRequest(
            id: id,
            kind: operation.kind == .upload ? .upload : .transfer
        ))
    }

    @MainActor
    func cancelTransfer(id: UUID) {
        operationCoordinator.cancel(id)
        dismissPresentation()
    }

    var trimmedNewFolderName: String {
        guard case .createFolder(let draft) = presentation else { return "" }
        return draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isRenameSubmitting: Bool {
        guard case .rename(let draft) = presentation else { return false }
        return draft.isSubmitting
    }

    var isMoveSubmitting: Bool {
        guard case .move(let draft) = presentation else { return false }
        return draft.isSubmitting
    }

    var isPermissionSubmitting: Bool {
        guard case .permissions(let draft) = presentation else { return false }
        return draft.isSubmitting
    }

    var permissionOriginalAccessBits: UInt32 {
        guard case .permissions(let draft) = presentation else { return 0 }
        return draft.originalAccessBits
    }

    var permissionPreservedBits: UInt32 {
        guard case .permissions(let draft) = presentation else { return 0 }
        return draft.preservedBits
    }

    var permissionErrorMessage: String? {
        guard case .permissions(let draft) = presentation else { return nil }
        return draft.errorMessage
    }

    var createFolderNameBinding: Binding<String> {
        Binding(
            get: {
                guard case .createFolder(let draft) = presentation else { return "" }
                return draft.name
            },
            set: { name in
                guard case .createFolder(var draft) = presentation else { return }
                draft.name = name
                presentation = .createFolder(draft)
            }
        )
    }

    var renameNameBinding: Binding<String> {
        Binding(
            get: {
                guard case .rename(let draft) = presentation else { return "" }
                return draft.name
            },
            set: { name in
                guard case .rename(var draft) = presentation else { return }
                draft.name = name
                presentation = .rename(draft)
            }
        )
    }

    var moveDestinationBinding: Binding<String> {
        Binding(
            get: {
                guard case .move(let draft) = presentation else { return "" }
                return draft.destinationDirectory
            },
            set: { destination in
                guard case .move(var draft) = presentation else { return }
                draft.destinationDirectory = destination
                presentation = .move(draft)
            }
        )
    }

    var permissionDraftBinding: Binding<RemoteFilePermissionDraft> {
        Binding(
            get: {
                guard case .permissions(let draft) = presentation else {
                    return RemoteFilePermissionDraft(accessBits: 0)
                }
                return draft.permissions
            },
            set: { permissions in
                guard case .permissions(var draft) = presentation else { return }
                draft.permissions = permissions
                presentation = .permissions(draft)
            }
        )
    }

    func dismissPresentation() {
        presentation = nil
    }

    func handlePendingToolbarCommand() {
        guard isActive, let command = browser.pendingToolbarCommand,
              command.serverId == server.id,
              command.tabId == fileTab.id else {
            return
        }

        browser.consumeToolbarCommand(command)

        switch command.action {
        case .upload(let destinationPath):
            beginUpload(to: destinationPath)
        case .createFolder(let destinationPath):
            beginCreateFolder(in: destinationPath)
        }
    }

    @ViewBuilder
    func browserActionMenu(currentPath: String) -> some View {
        Button {
            beginUpload(to: currentPath)
        } label: {
            Label(String(localized: "Upload…"), systemImage: "square.and.arrow.up")
        }

        Button {
            beginCreateFolder(in: currentPath)
        } label: {
            Label(String(localized: "New Folder…"), systemImage: "folder.badge.plus")
        }

        Divider()

        Button {
            copyPathToClipboard(currentPath)
        } label: {
            Label(String(localized: "Copy Path"), systemImage: "document.on.document")
        }
    }

    @ViewBuilder
    func entryActionMenu(_ entry: RemoteFileEntry) -> some View {
        switch entry.type {
        case .directory:
            Button {
                Task { await browser.openDirectory(entry, in: fileTab, server: server) }
            } label: {
                Label(String(localized: "Open"), systemImage: "folder")
            }

            Button {
                beginUpload(to: entry.path)
            } label: {
                Label(String(localized: "Upload…"), systemImage: "square.and.arrow.up")
            }

            Button {
                beginCreateFolder(in: entry.path)
            } label: {
                Label(String(localized: "New Folder…"), systemImage: "folder.badge.plus")
            }

            permissionMenuAction(for: entry)

        case .file, .other, .symlink:
            Button {
                previewEntry(entry)
            } label: {
                Label(String(localized: "Open"), systemImage: "doc.text")
            }

            Button {
                beginDownload(entry)
            } label: {
                Label(String(localized: "Download…"), systemImage: "arrow.down.circle")
            }

            Button {
                beginShare(entry)
            } label: {
                Label(String(localized: "Share…"), systemImage: "square.and.arrow.up")
            }

            Button {
                beginUpload(to: RemoteFilePath.parent(of: entry.path))
            } label: {
                Label(String(localized: "Upload Here…"), systemImage: "square.and.arrow.up")
            }

            Button {
                beginCreateFolder(in: RemoteFilePath.parent(of: entry.path))
            } label: {
                Label(String(localized: "New Folder Here…"), systemImage: "folder.badge.plus")
            }

            permissionMenuAction(for: entry)
        }

        Divider()

        renameAndMoveMenuActions(for: entry)
        deleteMenuAction(for: entry)

        Divider()

        clipboardMenuActions(for: entry)
    }

    @ViewBuilder
    func inspectorActionMenu(_ entry: RemoteFileEntry) -> some View {
        if entry.type != .directory {
            Button {
                beginDownload(entry)
            } label: {
                Label(String(localized: "Download…"), systemImage: "arrow.down.circle")
            }

            Button {
                beginShare(entry)
            } label: {
                Label(String(localized: "Share…"), systemImage: "square.and.arrow.up")
            }

            Divider()
        }

        permissionMenuAction(for: entry)
        renameAndMoveMenuActions(for: entry)

        Divider()

        clipboardMenuActions(for: entry)

        Divider()

        deleteMenuAction(for: entry)
    }

    @ViewBuilder
    func permissionMenuAction(for entry: RemoteFileEntry) -> some View {
        if canEditPermissions(for: entry) {
            Button {
                beginEditPermissions(entry)
            } label: {
                Label(String(localized: "Permissions…"), systemImage: "lock.shield")
            }
        }
    }

    @ViewBuilder
    func renameAndMoveMenuActions(for entry: RemoteFileEntry) -> some View {
        Button {
            beginRename(entry)
        } label: {
            Label(String(localized: "Rename…"), systemImage: "pencil")
        }

        Button {
            beginMove(entry)
        } label: {
            Label(String(localized: "Move…"), systemImage: "arrow.right.circle")
        }
    }

    @ViewBuilder
    func clipboardMenuActions(for entry: RemoteFileEntry) -> some View {
        Button {
            Clipboard.copy(entry.name)
        } label: {
            Label(String(localized: "Copy Name"), systemImage: "textformat")
        }

        Button {
            copyPathToClipboard(entry.path)
        } label: {
            Label(String(localized: "Copy Path"), systemImage: "document.on.document")
        }
    }

    func deleteMenuAction(for entry: RemoteFileEntry) -> some View {
        Button(role: .destructive) {
            requestDelete([entry])
        } label: {
            Label(String(localized: "Delete"), systemImage: "trash")
        }
    }
}
