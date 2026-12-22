#if os(macOS)
import AppKit
import SwiftUI

extension RemoteFileBrowserScreen {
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
