import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
import Combine

extension RemoteFileBrowserScreen {
    func beginInlineCreateFolder(in remotePath: String) {
        operationCoordinator.createUniqueFolder(
            in: remotePath,
            browser: browser,
            tab: fileTab,
            server: server,
            onSuccess: { createdPath, folderName in
                platformState.selectedPaths = [createdPath]
                browser.clearViewer(for: fileTab)
                platformState.inlineEditor = .rename(
                    entryPath: createdPath,
                    originalName: folderName,
                    proposedName: folderName,
                    isSubmitting: false
                )
            },
            onFailure: { error in
                presentOperationError(error)
            }
        )
    }

    func cancelInlineEdit() {
        guard platformState.inlineEditor?.isSubmitting != true else { return }
        platformState.inlineEditor = nil
    }

    func submitInlineEdit(_ proposedName: String) {
        guard let editor = platformState.inlineEditor, !editor.isSubmitting else { return }

        switch editor {
        case .createFolder(let parentPath, _, _):
            let trimmedName = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                platformState.inlineEditor = nil
                return
            }
            platformState.inlineEditor = .createFolder(
                parentPath: parentPath,
                proposedName: proposedName,
                isSubmitting: true
            )
            operationCoordinator.createFolder(
                named: proposedName,
                in: parentPath,
                browser: browser,
                tab: fileTab,
                server: server,
                onSuccess: { createdPath in
                    platformState.inlineEditor = nil
                    selectEntry(at: createdPath)
                },
                onFailure: { error in
                    platformState.inlineEditor = .createFolder(
                        parentPath: parentPath,
                        proposedName: proposedName,
                        isSubmitting: false
                    )
                    presentOperationError(error)
                }
            )

        case .rename(let entryPath, let originalName, _, _):
            guard let entry = browser.entries(for: fileTab).first(where: { $0.path == entryPath }) else {
                platformState.inlineEditor = nil
                return
            }
            platformState.inlineEditor = .rename(
                entryPath: entryPath,
                originalName: originalName,
                proposedName: proposedName,
                isSubmitting: true
            )
            operationCoordinator.rename(
                entry,
                to: proposedName,
                browser: browser,
                tab: fileTab,
                server: server,
                onSuccess: { destinationPath in
                    platformState.inlineEditor = nil
                    selectEntry(at: destinationPath)
                },
                onFailure: { error in
                    platformState.inlineEditor = .rename(
                        entryPath: entryPath,
                        originalName: originalName,
                        proposedName: proposedName,
                        isSubmitting: false
                    )
                    presentOperationError(error)
                }
            )
        }
    }

    func selectEntry(at path: String) {
        platformState.selectedPaths = [path]
        if let entry = browser.entries(for: fileTab).first(where: { $0.path == path }) {
            browser.focus(entry, in: fileTab)
        } else {
            browser.clearViewer(for: fileTab)
        }
    }

    func previewPanel(_ snapshot: Snapshot) -> some View {
        RemoteFileInspectorView(
            selectedEntry: snapshot.selectedEntry,
            viewerPayload: snapshot.viewerPayload,
            isLoadingViewer: snapshot.isLoadingViewer,
            viewerError: snapshot.viewerError,
            directoryError: snapshot.directoryError,
            chrome: .sidebar,
            backgroundColor: canvasColor,
            previewBackgroundColor: raisedSurfaceColor,
            sectionBackgroundColor: raisedSurfaceColor,
            onLoadPreview: { entry in
                Task { await browser.loadPreview(for: entry, in: fileTab, server: server) }
            },
            onDownloadPreview: { entry in
                Task {
                    await browser.loadPreview(for: entry, in: fileTab, server: server, allowLargeDownloads: true)
                }
            },
            onDownload: { entry in
                beginDownload(entry)
            },
            onShare: { entry in
                beginShare(entry)
            },
            onRename: { entry in
                beginRename(entry)
            },
            onMove: { entry in
                beginMove(entry)
            },
            onEditPermissions: { entry in
                guard canEditPermissions(for: entry) else { return }
                beginEditPermissions(entry)
            },
            onDelete: { entry in
                requestDelete([entry])
            },
            onClose: {
                browser.clearViewer(for: fileTab)
            },
            onSaveText: { entry, text in
                try await browser.saveTextPreview(text, for: entry, in: fileTab, server: server)
            }
        )
        .frame(maxHeight: .infinity, alignment: .top)
        .background(canvasColor)
    }

    func shouldShowPreview(_ snapshot: Snapshot) -> Bool {
        (snapshot.selectedEntry != nil && platformState.showsSelectionDetails)
            || snapshot.viewerPayload != nil || snapshot.viewerError != nil || snapshot.isLoadingViewer
    }

    func pathBar(_ snapshot: Snapshot) -> some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    breadcrumbButton(
                        title: server.name,
                        systemImage: "server.rack",
                        isCurrent: snapshot.currentPath == "/"
                    ) {
                        Task {
                            await browser.openBreadcrumb(
                                .init(title: server.name, path: "/"),
                                in: fileTab,
                                server: server
                            )
                        }
                    }

                    ForEach(Array(snapshot.breadcrumbs.dropFirst().enumerated()), id: \.element.id) { index, breadcrumb in
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)

                        breadcrumbButton(
                            title: breadcrumb.title,
                            systemImage: "folder.fill",
                            isCurrent: index == snapshot.breadcrumbs.dropFirst().count - 1
                        ) {
                            Task { await browser.openBreadcrumb(breadcrumb, in: fileTab, server: server) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            }

            Divider()

            HStack {
                Spacer(minLength: 0)

                Text(footerStatusLabel(snapshot))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .background(chromeSurfaceColor)
    }

    func effectiveSelection(snapshot: Snapshot, entries: [RemoteFileEntry]) -> Set<String> {
        let visiblePaths = Set(entries.map(\.id))
        var selection = platformState.selectedPaths.intersection(visiblePaths)

        if selection.isEmpty,
           let selectedPath = snapshot.selectedPath,
           visiblePaths.contains(selectedPath) {
            selection = [selectedPath]
        }

        return selection
    }

    func selectedTableEntries(for snapshot: Snapshot) -> [RemoteFileEntry] {
        let selectedPaths = effectiveSelection(snapshot: snapshot, entries: snapshot.entries)
        guard !selectedPaths.isEmpty else { return [] }
        return snapshot.entries.filter { selectedPaths.contains($0.id) }
    }

    func handleSelectionChange(
        _ selection: Set<String>,
        modifierFlags: NSEvent.ModifierFlags,
        entries: [RemoteFileEntry]
    ) {
        platformState.selectedPaths = selection

        guard selection.count == 1,
              let selectedPath = selection.first,
              let entry = entries.first(where: { $0.id == selectedPath }) else {
            browser.clearViewer(for: fileTab)
            return
        }

        let selectionModifiers = modifierFlags.intersection([.command, .shift])
        guard selectionModifiers.isEmpty || selection.count == 1 else {
            browser.clearViewer(for: fileTab)
            return
        }

        browser.focus(entry, in: fileTab)
    }

    func handleDroppedURLs(_ urls: [URL], to destinationPath: String) {
        guard !urls.isEmpty else { return }
        beginUploadFlow(
            urls: urls,
            to: destinationPath,
            initialMessage: String(localized: "Preparing dropped files.")
        )
    }

    func handleDroppedRemotePayload(_ payload: RemoteFileDragPayload, to destinationPath: String) {
        operationCoordinator.transferDroppedItems(
            to: destinationPath,
            browser: browser,
            tab: fileTab,
            server: server
        ) {
            [payload]
        }
    }

    func presentUploadPanel(for remotePath: String) {
        presentPanel { () -> NSOpenPanel in
            let panel = NSOpenPanel()
            panel.title = String(localized: "Upload to Remote Folder")
            panel.message = String(localized: "Choose files or folders to upload.")
            panel.prompt = String(localized: "Upload")
            panel.canChooseFiles = true
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = true
            panel.resolvesAliases = true
            return panel
        } accept: { [browser, fileTab, server] panel, coordinator in
            guard !panel.urls.isEmpty else { return }
            coordinator.upload(
                urls: panel.urls,
                to: remotePath,
                initialMessage: String(localized: "Preparing files for upload."),
                browser: browser, tab: fileTab, server: server
            )
        }
    }

    func presentDownloadPanel(for entry: RemoteFileEntry) {
        presentPanel {
            let panel = NSSavePanel()
            panel.title = String(localized: "Download Remote File")
            panel.message = String(localized: "Choose where to save the downloaded file.")
            panel.nameFieldStringValue = entry.name.isEmpty ? "download" : entry.name
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            return panel
        } accept: { [browser, server] panel, coordinator in
            guard let destination = panel.url else { return }
            coordinator.download(entry, to: destination, browser: browser, server: server)
        }
    }

    private func presentPanel<Panel: NSSavePanel>(
        make: @escaping @MainActor () -> Panel,
        accept: @escaping @MainActor (Panel, RemoteFileOperationCoordinator) -> Void
    ) {
        // SwiftUI may still be updating the view when it consumes the toolbar command.
        DispatchQueue.main.async { [weak platformState, weak operationCoordinator, browser, id = fileTab.id] in
            guard let anchor = platformState?.panelAnchor, let window = anchor.window, anchor.panel == nil,
                  let operationCoordinator, browser.owns(operationCoordinator, for: id) else { return }
            let panel = make()
            anchor.panel = panel
            panel.beginSheetModal(for: window) { [weak anchor, weak operationCoordinator, weak window] response in
                guard let anchor, anchor.panel === panel else { return }
                anchor.panel = nil
                guard response == .OK, let window, anchor.window === window,
                      let operationCoordinator, browser.owns(operationCoordinator, for: id) else { return }
                accept(panel, operationCoordinator)
            }
        }
    }

    func presentDeleteConfirmation(for entries: [RemoteFileEntry]) {
        let sortedEntries = entries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.icon = NSImage(systemSymbolName: "trash", accessibilityDescription: String(localized: "Delete"))

        if sortedEntries.count == 1, let entry = sortedEntries.first {
            alert.messageText = deleteAlertTitle(for: entry)
            alert.informativeText = deleteAlertMessage(for: entry)
        } else {
            alert.messageText = String(
                format: String(localized: "Delete %lld Items?"),
                Int64(sortedEntries.count)
            )

            let previewNames = sortedEntries.prefix(3).map(\.name).joined(separator: ", ")
            if sortedEntries.count > 3 {
                alert.informativeText = String(
                    format: String(localized: "This will permanently remove %@ and %lld more items from the remote server. This cannot be undone."),
                    previewNames,
                    Int64(sortedEntries.count - 3)
                )
            } else {
                alert.informativeText = String(
                    format: String(localized: "This will permanently remove %@ from the remote server. This cannot be undone."),
                    previewNames
                )
            }
        }

        alert.addButton(withTitle: String(localized: "Delete"))
        alert.addButton(withTitle: String(localized: "Cancel"))

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }
        deleteEntries(sortedEntries)
    }
}
#endif
