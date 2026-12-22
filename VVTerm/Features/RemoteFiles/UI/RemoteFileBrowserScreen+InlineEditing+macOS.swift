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
}
#endif
