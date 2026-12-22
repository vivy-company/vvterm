import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
import Combine

struct FilePanelAnchor: NSViewRepresentable {
    let state: RemoteFileBrowserPlatformState

    final class View: NSView {
        weak var panel: NSSavePanel?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { panel?.cancel(nil) }
            super.viewWillMove(toWindow: newWindow)
        }
    }

    func makeNSView(context: Context) -> View {
        let view = View()
        state.panelAnchor = view
        return view
    }

    func updateNSView(_ view: View, context: Context) {}
}

@MainActor
final class RemoteFileBrowserPlatformState: ObservableObject {
    enum InlineEditor: Equatable {
        case createFolder(parentPath: String, proposedName: String, isSubmitting: Bool)
        case rename(entryPath: String, originalName: String, proposedName: String, isSubmitting: Bool)

        var proposedName: String {
            switch self {
            case .createFolder(_, let proposedName, _),
                 .rename(_, _, let proposedName, _):
                return proposedName
            }
        }

        var isSubmitting: Bool {
            switch self {
            case .createFolder(_, _, let isSubmitting),
                 .rename(_, _, _, let isSubmitting):
                return isSubmitting
            }
        }

        var createFolderParentPath: String? {
            guard case .createFolder(let parentPath, _, _) = self else { return nil }
            return parentPath
        }

        var renameEntryPath: String? {
            guard case .rename(let entryPath, _, _, _) = self else { return nil }
            return entryPath
        }
    }
    weak var panelAnchor: FilePanelAnchor.View?
    @Published var inlineEditor: InlineEditor?
    @Published var selectedPaths: Set<String> = []
    @Published var showsSelectionDetails = false
}

extension RemoteFileBrowserScreen {
    @ViewBuilder
    func platformContent(_ snapshot: Snapshot) -> some View {
        browserContent(snapshot)
    }

    func platformSearchPresentation<Content: View>(_ content: Content) -> some View {
        content
    }

    func platformPresentation<Content: View>(_ content: Content) -> some View {
        content
            .background(FilePanelAnchor(state: platformState).frame(width: 0, height: 0))
            .overlay(alignment: .topTrailing) {
                if isActive, case .share(let item) = presentation {
                    RemoteFileSharePicker(item: item) {
                        finishSharing(item)
                    }
                    .frame(width: 1, height: 1)
                    .padding(.top, 12)
                    .padding(.trailing, 12)
                }
            }
            .sheet(item: macOSSheetPresentationBinding, onDismiss: dismissPresentation) { route in
                macOSSheet(for: route)
                    .adaptiveSoftScrollEdges()
            }
    }

    var macOSSheetPresentationBinding: Binding<RemoteFileBrowserPresentation?> {
        Binding(
            get: {
                guard isActive, presentation?.isMacOSSheet == true else { return nil }
                return presentation
            },
            set: { route in
                if let route {
                    presentation = route
                } else if presentation?.isMacOSSheet == true {
                    dismissPresentation()
                }
            }
        )
    }

    @ViewBuilder
    func macOSSheet(for route: RemoteFileBrowserPresentation) -> some View {
        switch route {
        case .move(let draft):
            moveSheet(entry: draft.entry)
        case .permissions(let draft):
            permissionSheet(entry: draft.entry)
        default:
            EmptyView()
        }
    }

    func platformDropPresentation<Content: View>(_ content: Content, snapshot: Snapshot) -> some View {
        content
    }

    func platformCurrentPathDidChange() {
        cancelInlineEdit()
        platformState.selectedPaths.removeAll()
    }

    func platformSelectionTrackingPresentation<Content: View>(
        _ content: Content,
        snapshot: Snapshot
    ) -> some View {
        content
            .task(id: snapshot.selectedPath) {
                guard let entry = snapshot.selectedEntry else {
                    platformState.showsSelectionDetails = false
                    return
                }
                guard !platformState.showsSelectionDetails else { return }
                // A new inspector would cover the right side of the row before the second click.
                if entry.type == .directory || entry.type == .symlink {
                    do {
                        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
                    } catch { return }
                }
                platformState.showsSelectionDetails = true
            }
            .onChange(of: snapshot.entries.map(\.id)) { visiblePaths in
                let nextSelection = platformState.selectedPaths.intersection(Set(visiblePaths))
                if nextSelection != platformState.selectedPaths {
                    platformState.selectedPaths = nextSelection
                }

                if let inlineRenamePath = platformState.inlineEditor?.renameEntryPath,
                   !visiblePaths.contains(inlineRenamePath),
                   platformState.inlineEditor?.isSubmitting == false {
                    platformState.inlineEditor = nil
                }
            }
            .onChange(of: snapshot.selectedPath) { newValue in
                guard platformState.selectedPaths.count <= 1 else { return }

                guard let newValue, snapshot.entries.contains(where: { $0.id == newValue }) else {
                    if !platformState.selectedPaths.isEmpty {
                        platformState.selectedPaths = []
                    }
                    return
                }

                if platformState.selectedPaths != [newValue] {
                    platformState.selectedPaths = [newValue]
                }
            }
    }

    func platformRenameSheetSizing<Content: View>(_ content: Content) -> some View {
        content.frame(
            minWidth: 460,
            idealWidth: 500,
            maxWidth: 560,
            minHeight: 220,
            idealHeight: 240,
            maxHeight: 280
        )
    }

    func platformMoveSheetSizing<Content: View>(_ content: Content) -> some View {
        content.frame(
            minWidth: 460,
            idealWidth: 500,
            maxWidth: 560,
            minHeight: 420,
            idealHeight: 520,
            maxHeight: 620
        )
    }

    func platformPermissionSheetSizing<Content: View>(_ content: Content) -> some View {
        content.frame(
            minWidth: 460,
            idealWidth: 500,
            maxWidth: 560,
            minHeight: 520,
            idealHeight: 580,
            maxHeight: 680
        )
    }

    func platformTransferCompletionAction(fileURL: URL?) -> NoticeAction? {
        guard let fileURL else { return nil }

        return NoticeAction(id: "show-in-finder", title: String(localized: "Show in Finder")) {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        }
    }

    func platformBeginUpload(to remotePath: String) {
        presentUploadPanel(for: remotePath)
    }

    func platformBeginDownload(_ entry: RemoteFileEntry) {
        presentDownloadPanel(for: entry)
    }

    func platformBeginCreateFolder(in remotePath: String) {
        beginInlineCreateFolder(in: remotePath)
    }

    func platformBeginRename(_ entry: RemoteFileEntry) {
        platformState.selectedPaths = [entry.id]
        browser.focus(entry, in: fileTab)
        platformState.inlineEditor = .rename(
            entryPath: entry.path,
            originalName: entry.name,
            proposedName: entry.name,
            isSubmitting: false
        )
    }

    func platformDidActivatePreviewEntry(_ entry: RemoteFileEntry) async {}

    func platformRequestDelete(_ entries: [RemoteFileEntry]) {
        presentDeleteConfirmation(for: entries)
    }

    func browserContent(_ snapshot: Snapshot) -> some View {
        GeometryReader { proxy in
            let splitMetrics = makeSplitMetrics(
                totalWidth: proxy.size.width,
                showsPreview: shouldShowPreview(snapshot)
            )

            VStack(spacing: 0) {
                // Keep the same AppKit table between the first and second clicks.
                HSplitView {
                    fileTable(snapshot)
                        .frame(
                            minWidth: splitMetrics.showsPreview ? minimumTableWidth : 0,
                            maxWidth: .infinity, maxHeight: .infinity
                        )

                    if splitMetrics.showsPreview {
                        previewPanel(snapshot)
                            .frame(
                                minWidth: minimumPreviewWidth,
                                idealWidth: splitMetrics.previewIdealWidth,
                                maxWidth: splitMetrics.previewMaximumWidth,
                                maxHeight: .infinity
                            )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()
                pathBar(snapshot)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(canvasColor)
            .contextMenu {
                browserActionMenu(currentPath: snapshot.currentPath)
            }
        }
    }

    func fileTable(_ snapshot: Snapshot) -> some View {
        MacOSRemoteFileTableView(
            isActive: isActive,
            entries: snapshot.entries,
            currentPath: snapshot.currentPath,
            selectedPaths: effectiveSelection(snapshot: snapshot, entries: snapshot.entries),
            sort: snapshot.sort,
            sortDirection: snapshot.sortDirection,
            inlineCreateFolderParentPath: platformState.inlineEditor?.createFolderParentPath,
            inlineRenamePath: platformState.inlineEditor?.renameEntryPath,
            inlineProposedName: platformState.inlineEditor?.proposedName ?? "",
            isInlineSubmitting: platformState.inlineEditor?.isSubmitting == true,
            onSelectionChange: { selection, modifierFlags in
                handleSelectionChange(selection, modifierFlags: modifierFlags, entries: snapshot.entries)
            },
            onActivate: { entry in
                previewEntry(entry)
            },
            onSortChange: { sort, direction in
                browser.updateSort(sort, direction: direction, for: fileTab)
            },
            onUploadDroppedURLs: { urls, destinationPath in
                handleDroppedURLs(urls, to: destinationPath)
            },
            onDropRemotePayload: { payload, destinationPath in
                handleDroppedRemotePayload(payload, to: destinationPath)
            },
            onBeginRemoteDrag: { payload in
                browser.beginDrag(payload)
            },
            onEndRemoteDrag: {
                browser.endDrag()
            },
            activeRemoteDragPayload: {
                browser.activeDragPayload
            },
            menuForEntry: { entry in
                appKitEntryMenu(for: entry)
            },
            menuForBackground: {
                appKitBackgroundMenu(currentPath: snapshot.currentPath)
            },
            exportEntry: { entry, destinationURL in
                try await browser.downloadItem(entry, to: destinationURL, server: server)
            },
            fileTypeIdentifier: { entry in
                RemoteFileItemProviderAdapter.fileTypeIdentifier(for: entry)
            },
            kindLabel: { entry in
                kindLabel(for: entry)
            },
            onSubmitInlineEdit: { proposedName in
                submitInlineEdit(proposedName)
            },
            onCancelInlineEdit: {
                cancelInlineEdit()
            },
            serverId: server.id
        )
        .background(canvasColor)
        .overlay {
            if let error = snapshot.directoryError {
                RemoteFileEmptyState(
                    icon: "exclamationmark.triangle.fill",
                    title: String(localized: "Browser Error"),
                    message: error.errorDescription ?? error.localizedDescription
                )
                .padding(32)
            }
        }
    }
}
#endif
