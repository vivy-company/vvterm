import SwiftUI

extension RemoteFileBrowserScreen {
    @ViewBuilder
    func renameSheet(entry: RemoteFileEntry) -> some View {
        platformRenameSheetSizing(RemoteFileRenameSheet(
            entry: entry,
            proposedName: renameNameBinding,
            isSubmitting: isRenameSubmitting,
            onCancel: resetRenamePrompt,
            onRename: { renameEntry() }
        ))
    }

    func moveSheet(entry: RemoteFileEntry) -> some View {
        let fileBrowser = browser
        let fileServer = server

        return platformMoveSheetSizing(RemoteFileMoveSheet(
            entry: entry,
            destinationDirectory: moveDestinationBinding,
            onLoadDirectories: { path in
                try await fileBrowser.listDirectories(at: path, server: fileServer)
            },
            isSubmitting: isMoveSubmitting,
            onCancel: resetMovePrompt,
            onMove: moveEntry
        ))
    }

    @ViewBuilder
    func deleteSheet(entry: RemoteFileEntry) -> some View {
        RemoteFileDeleteConfirmationSheet(
            entry: entry,
            message: deleteAlertMessage(for: entry),
            onCancel: dismissPresentation,
            onDelete: deleteEntry
        )
    }

    @ViewBuilder
    func permissionSheet(entry: RemoteFileEntry) -> some View {
        platformPermissionSheetSizing(RemoteFilePermissionEditorSheet(
            entry: entry,
            draft: permissionDraftBinding,
            originalAccessBits: permissionOriginalAccessBits,
            preservedBits: permissionPreservedBits,
            errorMessage: permissionErrorMessage,
            isSubmitting: isPermissionSubmitting,
            onCancel: resetPermissionEditor,
            onApply: applyPermissions
        ))
    }

    var alertPresentationBinding: Binding<RemoteFileBrowserPresentation?> {
        Binding(
            get: {
                guard isActive, presentation?.isAlert == true else { return nil }
                return presentation
            },
            set: { route in
                if let route {
                    presentation = route
                } else if presentation?.isAlert == true {
                    dismissPresentation()
                }
            }
        )
    }

    func alert(for route: RemoteFileBrowserPresentation) -> Alert {
        switch route {
        case .operationError(let message):
            Alert(
                title: Text(String(localized: "Files")),
                message: Text(message),
                dismissButton: .cancel(Text(String(localized: "OK")), action: dismissPresentation)
            )
        case .transferCancellation(let request):
            Alert(
                title: Text(request.kind.confirmationTitle),
                message: Text(request.kind.confirmationMessage),
                primaryButton: .cancel(Text(request.kind.keepButtonTitle), action: dismissPresentation),
                secondaryButton: .destructive(Text(request.kind.cancelButtonTitle)) {
                    cancelTransfer(id: request.id)
                }
            )
        default:
            Alert(title: Text(String(localized: "Files")))
        }
    }

    func deleteAlertMessage(for entry: RemoteFileEntry) -> String {
        let itemName = entry.name.isEmpty ? entry.path : entry.name
        return String(
            format: String(localized: "This will permanently remove \"%@\" from the remote server. This cannot be undone."),
            itemName
        )
    }
}
