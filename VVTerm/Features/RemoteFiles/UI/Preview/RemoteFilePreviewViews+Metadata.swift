import AVKit
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension RemoteFileInspectorView {
    private func metadataSection(for entry: RemoteFileEntry) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Information"))
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)

            VStack(spacing: 0) {
                metadataRow(String(localized: "Name"), value: entry.name)
                metadataDivider
                metadataRow(String(localized: "Kind"), value: kindLabel(for: entry))
                metadataDivider
                metadataRow(String(localized: "Location"), value: entry.path)
                metadataDivider
                metadataRow(String(localized: "Size"), value: sizeLabel(for: entry))
                metadataDivider
                metadataRow(String(localized: "Modified"), value: modifiedLabel(for: entry))

                if let permissions = entry.formattedPermissions {
                    metadataDivider
                    metadataRow(String(localized: "Permissions"), value: permissions)
                }

                if let target = entry.symlinkTarget {
                    metadataDivider
                    metadataRow(String(localized: "Symlink"), value: target)
                }
            }

            if showsPrimaryActions(for: entry) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(String(localized: "Actions"))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)

                    VStack(alignment: .leading, spacing: 10) {
                        if canDownload(entry) {
                            inspectorActionButton(
                                title: String(localized: "Download…"),
                                systemImage: "arrow.down.circle"
                            ) {
                                onDownload?(entry)
                            }
                        }

                        if onRename != nil {
                            inspectorActionButton(
                                title: String(localized: "Rename…"),
                                systemImage: "pencil"
                            ) {
                                onRename?(entry)
                            }
                        }

                        if onMove != nil {
                            inspectorActionButton(
                                title: String(localized: "Move…"),
                                systemImage: "arrow.right.circle"
                            ) {
                                onMove?(entry)
                            }
                        }

                        if canEditPermissions(entry) {
                            inspectorActionButton(
                                title: String(localized: "Permissions…"),
                                systemImage: "lock.shield"
                            ) {
                                onEditPermissions?(entry)
                            }
                        }
                    }
                }
            }

            if onDelete != nil {
                VStack(alignment: .leading, spacing: 12) {
                    Text(String(localized: "Remove"))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)

                    inspectorActionButton(
                        title: String(localized: "Delete"),
                        systemImage: "trash",
                        tint: .red
                    ) {
                        onDelete?(entry)
                    }
                }
            }
        }
    }

    func metadataFormSection(for entry: RemoteFileEntry) -> some View {
        Section(String(localized: "Information")) {
            metadataFormRow(String(localized: "Name"), value: entry.name)
            metadataFormRow(String(localized: "Kind"), value: kindLabel(for: entry))
            metadataFormMultilineRow(String(localized: "Location"), value: entry.path)
            metadataFormRow(String(localized: "Size"), value: sizeLabel(for: entry))
            metadataFormRow(String(localized: "Modified"), value: modifiedLabel(for: entry))

            if let permissions = entry.formattedPermissions {
                metadataFormRow(String(localized: "Permissions"), value: permissions)
            }

            if let target = entry.symlinkTarget {
                metadataFormMultilineRow(String(localized: "Symlink"), value: target)
            }
        }
    }

    func primaryActionsFormSection(for entry: RemoteFileEntry) -> some View {
        Section(String(localized: "Actions")) {
            if canDownload(entry) {
                Button {
                    onDownload?(entry)
                } label: {
                    Label(String(localized: "Download"), systemImage: "arrow.down.circle")
                }
            }

            if canShare(entry) {
                Button {
                    onShare?(entry)
                } label: {
                    Label(String(localized: "Share"), systemImage: "square.and.arrow.up")
                }
            }

            if onRename != nil {
                Button {
                    onRename?(entry)
                } label: {
                    Label(String(localized: "Rename"), systemImage: "pencil")
                }
            }

            if onMove != nil {
                Button {
                    onMove?(entry)
                } label: {
                    Label(String(localized: "Move"), systemImage: "arrow.right.circle")
                }
            }

            if canEditPermissions(entry) {
                Button {
                    onEditPermissions?(entry)
                } label: {
                    Label(String(localized: "Permissions"), systemImage: "lock.shield")
                }
            }
        }
    }

    func deleteFormSection(for entry: RemoteFileEntry) -> some View {
        Section {
            Button(role: .destructive) {
                onDelete?(entry)
            } label: {
                Label {
                    Text(String(localized: "Delete"))
                } icon: {
                    Image(systemName: "trash")
                        .foregroundStyle(.red)
                }
            }
        }
    }

    func inspectorHeader(for entry: RemoteFileEntry) -> some View {
        HStack(alignment: .top, spacing: chrome == .sidebar ? 12 : 14) {
            RoundedRectangle(cornerRadius: inspectorHeaderIconCornerRadius, style: .continuous)
                .fill(sectionBackground)
                .frame(width: inspectorHeaderIconSize, height: inspectorHeaderIconSize)
                .overlay {
                    Image(systemName: entry.iconName)
                        .font(.system(size: inspectorHeaderSymbolSize, weight: .medium))
                        .foregroundStyle(inspectorIconTint(for: entry))
                }

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name)
                    .font(inspectorHeaderTitleFont)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(inspectorSubtitle(for: entry))
                    .font(inspectorHeaderSubtitleFont)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if chrome == .sidebar {
                HStack(spacing: 6) {
                    Menu {
                        sidebarInspectorActionMenu(for: entry)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(Text("File Actions"))

                    if onClose != nil {
                        closeInspectorButton
                    }
                }
            }
        }
    }

    var closeInspectorButton: some View {
        Button {
            onClose?()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .semibold))
        }
        .buttonStyle(.borderless)
        .help(Text("Close Preview"))
    }

    @ViewBuilder
    private func sidebarInspectorActionMenu(for entry: RemoteFileEntry) -> some View {
        if canDownload(entry) {
            Button {
                onDownload?(entry)
            } label: {
                Label(String(localized: "Download…"), systemImage: "arrow.down.circle")
            }
        }

        if canShare(entry) {
            Button {
                onShare?(entry)
            } label: {
                Label(String(localized: "Share…"), systemImage: "square.and.arrow.up")
            }
        }

        if canDownload(entry) || canShare(entry) {
            Divider()
        }

        if canEditPermissions(entry) {
            Button {
                onEditPermissions?(entry)
            } label: {
                Label(String(localized: "Permissions…"), systemImage: "lock.shield")
            }
        }

        if onRename != nil {
            Button {
                onRename?(entry)
            } label: {
                Label(String(localized: "Rename…"), systemImage: "pencil")
            }
        }

        if onMove != nil {
            Button {
                onMove?(entry)
            } label: {
                Label(String(localized: "Move…"), systemImage: "arrow.right.circle")
            }
        }

        Divider()

        Button {
            Clipboard.copy(entry.name)
        } label: {
            Label(String(localized: "Copy Name"), systemImage: "textformat")
        }

        Button {
            Clipboard.copy(entry.path)
        } label: {
            Label(String(localized: "Copy Path"), systemImage: "document.on.document")
        }

        if onDelete != nil {
            Divider()

            Button(role: .destructive) {
                onDelete?(entry)
            } label: {
                Label(String(localized: "Delete"), systemImage: "trash")
            }
        }
    }

    private func inspectorSubtitle(for entry: RemoteFileEntry) -> String {
        let kind = kindLabel(for: entry)
        let size = sizeLabel(for: entry)
        guard size != "—" else { return kind }
        return "\(kind) - \(size)"
    }

    private func metadataFormRow(_ key: String, value: String) -> some View {
        LabeledContent {
            Text(value)
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .textSelection(.enabled)
        } label: {
            Text(key)
        }
    }

    private func metadataFormMultilineRow(_ key: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(key)
                .foregroundStyle(.primary)

            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}
