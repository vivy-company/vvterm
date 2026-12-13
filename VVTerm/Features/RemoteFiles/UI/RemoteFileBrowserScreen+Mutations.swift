import SwiftUI
import UniformTypeIdentifiers

extension RemoteFileBrowserScreen {
    func createFolder() {
        guard case .createFolder(var draft) = presentation else { return }
        guard !draft.isSubmitting else { return }
        guard !trimmedNewFolderName.isEmpty else {
            resetNewFolderPrompt()
            return
        }
        draft.isSubmitting = true
        presentation = .createFolder(draft)
        let destinationPath = draft.destinationPath
        let folderNameInput = draft.name

        operationCoordinator.createFolder(
            named: folderNameInput,
            in: destinationPath,
            browser: browser,
            tab: fileTab,
            server: server,
            onSuccess: { _ in
                resetNewFolderPrompt()
            },
            onFailure: { error in
                guard case .createFolder(var current) = presentation,
                      current.destinationPath == destinationPath else { return }
                current.isSubmitting = false
                presentation = .createFolder(current)
                presentOperationError(error)
            }
        )
    }

    func renameEntry() {
        guard case .rename(var draft) = presentation, !draft.isSubmitting else { return }
        draft.isSubmitting = true
        presentation = .rename(draft)
        let entry = draft.entry
        let nameInput = draft.name

        operationCoordinator.rename(
            entry,
            to: nameInput,
            browser: browser,
            tab: fileTab,
            server: server,
            onSuccess: { _ in
                resetRenamePrompt()
            },
            onFailure: { error in
                guard case .rename(var current) = presentation,
                      current.entry.id == entry.id else { return }
                current.isSubmitting = false
                presentation = .rename(current)
                presentOperationError(error)
            }
        )
    }

    func moveEntry() {
        guard case .move(var draft) = presentation, !draft.isSubmitting else { return }
        draft.isSubmitting = true
        presentation = .move(draft)
        let entry = draft.entry
        let destinationInput = draft.destinationDirectory

        operationCoordinator.move(
            entry,
            to: destinationInput,
            browser: browser,
            tab: fileTab,
            server: server,
            onSuccess: {
                resetMovePrompt()
            },
            onFailure: { error in
                guard case .move(var current) = presentation,
                      current.entry.id == entry.id else { return }
                current.isSubmitting = false
                presentation = .move(current)
                presentOperationError(error)
            }
        )
    }

    func deleteEntry() {
        guard case .delete(let entry) = presentation else { return }
        dismissPresentation()

        deleteEntries([entry])
    }

    func deleteEntries(_ entries: [RemoteFileEntry]) {
        guard !entries.isEmpty else { return }

        operationCoordinator.delete(
            entries,
            browser: browser,
            tab: fileTab,
            server: server,
            onFailure: { presentOperationError($0) }
        )
    }

    func requestDelete(_ entries: [RemoteFileEntry]) {
        guard !entries.isEmpty else { return }
        platformRequestDelete(entries)
    }

    func resetNewFolderPrompt() {
        if case .createFolder = presentation { dismissPresentation() }
    }

    func resetRenamePrompt() {
        if case .rename = presentation { dismissPresentation() }
    }

    func resetMovePrompt() {
        if case .move = presentation { dismissPresentation() }
    }

    func applyPermissions() {
        guard case .permissions(var draft) = presentation, !draft.isSubmitting else { return }
        draft.errorMessage = nil
        draft.isSubmitting = true
        presentation = .permissions(draft)
        let entry = draft.entry
        operationCoordinator.changePermissions(
            for: entry,
            draft: draft.permissions,
            preservedBits: draft.preservedBits,
            fileTypeBits: draft.fileTypeBits,
            browser: browser,
            tab: fileTab,
            server: server,
            onSuccess: {
                resetPermissionEditor()
            },
            onFailure: { error in
                guard case .permissions(var current) = presentation,
                      current.entry.id == entry.id else { return }
                current.isSubmitting = false
                current.errorMessage = remoteOperationErrorMessage(for: error)
                presentation = .permissions(current)
            }
        )
    }

    func resetPermissionEditor() {
        if case .permissions = presentation { dismissPresentation() }
    }

    func cleanupDownloadExport() {
        guard case .downloadExport(let export) = presentation else { return }
        operationCoordinator.releasePreparedFile(export.transferID)
        dismissPresentation()
    }

    func cleanupShareItem() {
        guard case .share(let item) = presentation else { return }
        operationCoordinator.releasePreparedFile(item.id)
        dismissPresentation()
    }

    func finishSharing(_ item: RemoteFileShareItem) {
        guard case .share(let current) = presentation, current.id == item.id else { return }
        cleanupShareItem()
    }

    func currentFolderTitle(for path: String) -> String {
        RemoteFilePath.breadcrumbs(for: path).last?.title ?? "/"
    }

    func itemCountLabel(for count: Int) -> String {
        count == 1
            ? LocalizedFormat.string("%lld item", Int64(count))
            : LocalizedFormat.string("%lld items", Int64(count))
    }

    func modifiedLabel(for entry: RemoteFileEntry) -> String {
        guard let modifiedAt = entry.modifiedAt else { return "—" }
        return modifiedAt.formatted(date: .abbreviated, time: .shortened)
    }

    func deleteAlertTitle(for entry: RemoteFileEntry) -> String {
        switch entry.type {
        case .directory:
            return String(localized: "Delete Folder?")
        case .file:
            return String(localized: "Delete File?")
        case .symlink, .other:
            return String(localized: "Delete Item?")
        }
    }

    func sizeLabel(for entry: RemoteFileEntry) -> String {
        guard entry.type != .directory, let size = entry.size else { return "—" }
        return RemoteFileByteCountFormatter.string(from: size)
    }

    func kindLabel(for entry: RemoteFileEntry) -> String {
        switch entry.type {
        case .directory:
            return String(localized: "Folder")
        case .symlink:
            return String(localized: "Symlink")
        case .other:
            return String(localized: "Document")
        case .file:
            let ext = URL(fileURLWithPath: entry.name).pathExtension.lowercased()
            switch ext {
            case "yaml", "yml":
                return String(localized: "YAML Document")
            case "json":
                return String(localized: "JSON Document")
            case "md":
                return String(localized: "Markdown Document")
            case "txt", "log":
                return String(localized: "Text Document")
            case "swift":
                return String(localized: "Swift Source")
            case "sh", "bash", "zsh":
                return String(localized: "Shell Script")
            case "png", "jpg", "jpeg", "gif", "webp", "heic":
                return String(localized: "Image")
            case "zip", "tar", "gz", "tgz", "xz", "bz2":
                return String(localized: "Archive")
            default:
                return String(localized: "Document")
            }
        }
    }
}
