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
        let selectedEntries = snapshot.entries.filter { platformState.selectedPaths.contains($0.id) }
        guard selectedEntries.count > 1,
              selectedEntries.contains(where: { $0.id == entry.id }) else {
            return [entry]
        }
        return selectedEntries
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

    func footerStatusLabel(_ snapshot: Snapshot) -> String {
        let selectedEntries = selectedTableEntries(for: snapshot)
        var parts: [String] = []

        if selectedEntries.isEmpty {
            parts.append(itemCountLabel(for: snapshot.entries.count))
            if snapshot.isTruncated {
                parts.append(String(localized: "Listing truncated"))
            }
        } else {
            parts.append(selectionCountLabel(for: selectedEntries.count))
            if let totalBytes = totalSelectedBytes(for: selectedEntries) {
                parts.append(
                    String(
                        format: String(localized: "%@ total"),
                        RemoteFileByteCountFormatter.string(from: totalBytes)
                    )
                )
            }
        }

        if let availableBytes = snapshot.filesystemStatus?.availableBytes {
            parts.append(
                String(
                    format: String(localized: "%@ available"),
                    RemoteFileByteCountFormatter.string(from: availableBytes)
                )
            )
        }

        return parts.joined(separator: ", ")
    }

    func selectionCountLabel(for count: Int) -> String {
        count == 1
            ? String(localized: "1 selected")
            : String(format: String(localized: "%lld selected"), Int64(count))
    }

    func totalSelectedBytes(for entries: [RemoteFileEntry]) -> UInt64? {
        let fileSizes = entries.compactMap { entry -> UInt64? in
            guard entry.type != .directory else { return nil }
            return entry.size
        }
        guard !fileSizes.isEmpty else { return nil }

        var total: UInt64 = 0
        for size in fileSizes {
            let result = total.addingReportingOverflow(size)
            total = result.partialValue
            if result.overflow {
                return UInt64.max
            }
        }

        return total
    }

    func breadcrumbButton(
        title: String,
        systemImage: String,
        isCurrent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(systemImage == "server.rack" ? Color.accentColor : folderTint)

                Text(title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(isCurrent ? .primary : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }

    var folderTint: Color {
        Color(nsColor: .systemBlue)
    }

    var canvasColor: Color {
        Color(nsColor: .windowBackgroundColor)
    }

    var minimumPreviewWidth: CGFloat {
        220
    }

    var maximumPreviewWidth: CGFloat {
        440
    }

    var minimumTableWidth: CGFloat {
        220
    }

    func makeSplitMetrics(totalWidth: CGFloat, showsPreview: Bool) -> (showsPreview: Bool, previewIdealWidth: CGFloat, previewMaximumWidth: CGFloat) {
        guard showsPreview else {
            return (false, 0, 0)
        }

        let splitDividerAllowance: CGFloat = 12
        let availablePreviewWidth = totalWidth - minimumTableWidth - splitDividerAllowance

        guard availablePreviewWidth >= minimumPreviewWidth else {
            return (false, 0, 0)
        }

        let previewMaximumWidth = min(maximumPreviewWidth, availablePreviewWidth)
        let previewIdealWidth = min(
            previewMaximumWidth,
            max(minimumPreviewWidth, totalWidth * 0.34)
        )

        return (true, previewIdealWidth, previewMaximumWidth)
    }

    var chromeSurfaceColor: Color {
        Color(nsColor: .windowBackgroundColor)
    }

    var raisedSurfaceColor: Color {
        Color(nsColor: .controlBackgroundColor)
    }
}
#endif
