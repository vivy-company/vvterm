import SwiftUI

#if os(iOS)
import Combine
import UIKit

@MainActor
final class RemoteFileBrowserPlatformState: ObservableObject {
    @Published var searchQuery = ""
}

extension RemoteFileBrowserScreen {
    @ViewBuilder
    func platformContent(_ snapshot: Snapshot) -> some View {
        browserContent(snapshot)
    }

    func platformSearchPresentation<Content: View>(_ content: Content) -> some View {
        content
            .searchable(text: $platformState.searchQuery, prompt: String(localized: "Search Files"))
    }

    func platformPresentation<Content: View>(_ content: Content) -> some View {
        content
            .sheet(item: iosSheetPresentationBinding, onDismiss: dismissPresentation) { route in
                iosSheet(for: route)
                    .adaptiveSoftScrollEdges()
            }
    }

    var iosSheetPresentationBinding: Binding<RemoteFileBrowserPresentation?> {
        Binding(
            get: {
                guard presentation?.isIOSSheet == true else { return nil }
                return presentation
            },
            set: { route in
                if let route {
                    presentation = route
                } else if presentation?.isIOSSheet == true {
                    dismissPresentation()
                }
            }
        )
    }

    @ViewBuilder
    func iosSheet(for route: RemoteFileBrowserPresentation) -> some View {
        switch route {
        case .upload(let destinationPath):
            RemoteFileImportPicker { result in
                handleUploadSelection(result, toPresentedDestination: destinationPath)
            }
        case .share(let item):
            RemoteFileShareSheet(item: item) {
                finishSharing(item)
            }
        case .createFolder(let draft):
            RemoteFileCreateFolderSheet(
                destinationPath: draft.destinationPath,
                folderName: createFolderNameBinding,
                isSubmitting: draft.isSubmitting,
                onCancel: resetNewFolderPrompt,
                onCreate: createFolder
            )
        case .rename(let draft):
            renameSheet(entry: draft.entry)
        case .move(let draft):
            moveSheet(entry: draft.entry)
        case .delete(let entry):
            deleteSheet(entry: entry)
        case .permissions(let draft):
            permissionSheet(entry: draft.entry)
        case .downloadExport, .operationError, .transferCancellation:
            EmptyView()
        }
    }

    func platformDropPresentation<Content: View>(_ content: Content, snapshot: Snapshot) -> some View {
        content
            .onDrop(of: remoteRowDropTypeIdentifiers, isTargeted: $isDropTargeted) { providers in
                handleCurrentDirectoryDrop(providers, to: snapshot.currentPath)
            }
    }

    func platformCurrentPathDidChange() {}

    func platformSelectionTrackingPresentation<Content: View>(
        _ content: Content,
        snapshot: Snapshot
    ) -> some View {
        content
    }

    func platformRenameSheetSizing<Content: View>(_ content: Content) -> some View {
        content
    }

    func platformMoveSheetSizing<Content: View>(_ content: Content) -> some View {
        content
    }

    func platformPermissionSheetSizing<Content: View>(_ content: Content) -> some View {
        content
    }

    func platformTransferCompletionAction(fileURL: URL?) -> NoticeAction? {
        nil
    }

    func platformBeginUpload(to remotePath: String) {
        presentation = .upload(destinationPath: remotePath)
    }

    func platformBeginDownload(_ entry: RemoteFileEntry) {
        cleanupDownloadExport()
        operationCoordinator.prepareFile(
            entry,
            purpose: .downloadExport,
            browser: browser,
            tab: fileTab,
            server: server
        ) { file in
                presentation = .downloadExport(.init(
                    document: RemoteFileDownloadDocument(sourceURL: file.url),
                    filename: file.filename,
                    transferID: file.id
                ))
        }
    }

    func platformBeginCreateFolder(in remotePath: String) {
        presentation = .createFolder(.init(destinationPath: remotePath))
    }

    func platformBeginRename(_ entry: RemoteFileEntry) {
        presentation = .rename(.init(entry: entry, name: entry.name))
    }

    func platformDidActivatePreviewEntry(_ entry: RemoteFileEntry) async {
        guard browser.selectedEntryPath(for: fileTab) == entry.path else { return }

        await MainActor.run {
            presentedPreviewPath = entry.path
        }
    }

    func platformRequestDelete(_ entries: [RemoteFileEntry]) {
        guard entries.count == 1, let entry = entries.first else { return }
        presentation = .delete(entry)
    }
}
#endif
