import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
import Combine

extension RemoteFileBrowserScreen {
    func appKitBackgroundMenu(currentPath: String) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(
            makeMacOSMenuItem(
                title: String(localized: "Upload…"),
                systemImage: "square.and.arrow.up"
            ) {
                beginUpload(to: currentPath)
            }
        )
        menu.addItem(
            makeMacOSMenuItem(
                title: String(localized: "New Folder"),
                systemImage: "folder.badge.plus"
            ) {
                beginCreateFolder(in: currentPath)
            }
        )
        menu.addItem(makeMacOSSeparatorMenuItem())
        menu.addItem(
            makeMacOSMenuItem(
                title: String(localized: "Copy Path"),
                systemImage: "document.on.document"
            ) {
                Clipboard.copy(currentPath)
            }
        )
        return menu
    }

    func appKitEntryMenu(for entry: RemoteFileEntry) -> NSMenu {
        let targetEntries = contextMenuEntries(for: entry)
        if targetEntries.count > 1 {
            return appKitMultiEntryMenu(for: targetEntries)
        }

        let menu = NSMenu()

        switch entry.type {
        case .directory:
            menu.addItem(
                makeMacOSMenuItem(title: String(localized: "Open"), systemImage: "folder") {
                    Task { await browser.openDirectory(entry, in: fileTab, server: server) }
                }
            )
            menu.addItem(
                makeMacOSMenuItem(title: String(localized: "Upload…"), systemImage: "square.and.arrow.up") {
                    beginUpload(to: entry.path)
                }
            )
            menu.addItem(
                makeMacOSMenuItem(title: String(localized: "New Folder"), systemImage: "folder.badge.plus") {
                    beginCreateFolder(in: entry.path)
                }
            )
            if canEditPermissions(for: entry) {
                menu.addItem(
                    makeMacOSMenuItem(title: String(localized: "Permissions…"), systemImage: "lock.shield") {
                        beginEditPermissions(entry)
                    }
                )
            }

        case .file, .other, .symlink:
            menu.addItem(
                makeMacOSMenuItem(title: String(localized: "Open"), systemImage: "doc.text") {
                    previewEntry(entry)
                }
            )
            menu.addItem(
                makeMacOSMenuItem(title: String(localized: "Download…"), systemImage: "arrow.down.circle") {
                    beginDownload(entry)
                }
            )
            menu.addItem(
                makeMacOSMenuItem(title: String(localized: "Share…"), systemImage: "square.and.arrow.up") {
                    beginShare(entry)
                }
            )
            menu.addItem(
                makeMacOSMenuItem(title: String(localized: "Upload Here…"), systemImage: "square.and.arrow.up") {
                    beginUpload(to: RemoteFilePath.parent(of: entry.path))
                }
            )
            menu.addItem(
                makeMacOSMenuItem(title: String(localized: "New Folder Here"), systemImage: "folder.badge.plus") {
                    beginCreateFolder(in: RemoteFilePath.parent(of: entry.path))
                }
            )
            if canEditPermissions(for: entry) {
                menu.addItem(
                    makeMacOSMenuItem(title: String(localized: "Permissions…"), systemImage: "lock.shield") {
                        beginEditPermissions(entry)
                    }
                )
            }
        }

        menu.addItem(makeMacOSSeparatorMenuItem())
        menu.addItem(
            makeMacOSMenuItem(title: String(localized: "Rename"), systemImage: "pencil") {
                beginRename(entry)
            }
        )
        menu.addItem(
            makeMacOSMenuItem(title: String(localized: "Move…"), systemImage: "arrow.right.circle") {
                beginMove(entry)
            }
        )
        menu.addItem(
            makeMacOSMenuItem(title: String(localized: "Delete"), systemImage: "trash") {
                requestDelete([entry])
            }
        )

        menu.addItem(makeMacOSSeparatorMenuItem())
        menu.addItem(
            makeMacOSMenuItem(title: String(localized: "Copy Name"), systemImage: "textformat") {
                Clipboard.copy(entry.name)
            }
        )
        menu.addItem(
            makeMacOSMenuItem(title: String(localized: "Copy Path"), systemImage: "document.on.document") {
                Clipboard.copy(entry.path)
            }
        )

        return menu
    }

    func contextMenuEntries(for entry: RemoteFileEntry) -> [RemoteFileEntry] {
        let paths = platformState.selectedPaths
        guard paths.count > 1, paths.contains(entry.id) else { return [entry] }
        let listing = snapshot.listing
        guard listing.row(for: entry.id) != nil else { return [entry] }
        return paths.compactMap(listing.entry(at:))
    }

    func appKitMultiEntryMenu(for entries: [RemoteFileEntry]) -> NSMenu {
        let sortedEntries = entries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let menu = NSMenu()

        let title = String(
            format: String(localized: "%lld Selected"),
            Int64(sortedEntries.count)
        )
        let titleItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        menu.addItem(makeMacOSSeparatorMenuItem())
        menu.addItem(
            makeMacOSMenuItem(title: String(localized: "Delete"), systemImage: "trash") {
                requestDelete(sortedEntries)
            }
        )

        menu.addItem(makeMacOSSeparatorMenuItem())
        menu.addItem(
            makeMacOSMenuItem(title: String(localized: "Copy Names"), systemImage: "textformat") {
                Clipboard.copy(sortedEntries.map(\.name).joined(separator: "\n"))
            }
        )
        menu.addItem(
            makeMacOSMenuItem(title: String(localized: "Copy Paths"), systemImage: "document.on.document") {
                Clipboard.copy(sortedEntries.map(\.path).joined(separator: "\n"))
            }
        )

        return menu
    }
}
#endif
