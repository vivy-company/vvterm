import AVKit
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension RemoteFileInspectorView {
    @ViewBuilder
    func previewFormSection(for selectedEntry: RemoteFileEntry) -> some View {
        Section {
            if let viewerPayload, viewerPayload.entry.path == selectedEntry.path {
                switch viewerPayload.previewKind {
                case .text:
                    textPreviewSection(
                        viewerPayload,
                        selectedEntry: selectedEntry,
                        useSectionBackground: false,
                        showsHeader: false
                    )
                case .image, .video:
                    mediaPreviewSection(viewerPayload, showsHeader: false)
                case .unavailable:
                    if viewerPayload.requiresExplicitDownload {
                        previewDownloadPrompt(viewerPayload)
                    } else {
                        inspectorStatusMessage(
                            title: String(localized: "Preview Unavailable"),
                            message: viewerPayload.unavailableMessage
                                ?? String(localized: "Inline preview is unavailable for this file."),
                            systemImage: "doc.text.magnifyingglass"
                        )
                    }
                }
            } else if isLoadingViewer {
                inspectorLoadingMessage(
                    title: String(localized: "Loading Preview"),
                    message: String(localized: "Fetching the remote file contents.")
                )
            } else if let viewerError {
                inspectorStatusMessage(
                    title: String(localized: "Preview Unavailable"),
                    message: viewerError.errorDescription ?? viewerError.localizedDescription,
                    systemImage: "exclamationmark.triangle.fill"
                )

                if let onLoadPreview {
                    Button(String(localized: "Retry Preview")) {
                        onLoadPreview(selectedEntry)
                    }
                }
            } else {
                inspectorLoadingMessage(
                    title: String(localized: "Loading Preview"),
                    message: String(localized: "Fetching the remote file contents.")
                )
            }
        } header: {
            Text(String(localized: "Preview"))
        }
    }

    var textSaveErrorBinding: Binding<Bool> {
        Binding(
            get: { textSaveErrorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    textSaveErrorMessage = nil
                }
            }
        )
    }

    func saveEditedText(for entry: RemoteFileEntry) async {
        guard let onSaveText else { return }

        isSavingText = true
        do {
            try await onSaveText(entry, editableText)
            isEditingText = false
            textSaveErrorMessage = nil
        } catch {
            textSaveErrorMessage = error.localizedDescription
        }
        isSavingText = false
    }

    func inspectorStatusMessage(title: String, message: String, systemImage: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)

            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    private func inspectorLoadingMessage(title: String, message: String) -> some View {
        VStack(spacing: 10) {
            ProgressView()

            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    func inspectorIconTint(for entry: RemoteFileEntry) -> Color {
        switch entry.type {
        case .directory:
            return .accentColor
        case .symlink:
            return .secondary
        case .other:
            return .secondary
        case .file:
            return .primary
        }
    }

    func metadataRow(_ key: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 18) {
            Text(key)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: metadataLabelWidth, alignment: .leading)

            Text(value)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 11)
    }

    func inspectorActionButton(
        title: String,
        systemImage: String,
        tint: Color = .primary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.body.weight(.semibold))
                    .frame(width: 18)

                Text(title)
                    .font(.body.weight(.semibold))

                Spacer(minLength: 12)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(sectionBackground)
            )
        }
        .buttonStyle(.plain)
    }

    var metadataDivider: some View {
        Divider()
    }

    func canDownload(_ entry: RemoteFileEntry) -> Bool {
        entry.type != .directory && onDownload != nil
    }

    var inspectorHeaderIconSize: CGFloat {
        chrome == .sidebar ? 36 : 56
    }

    var inspectorHeaderIconCornerRadius: CGFloat {
        chrome == .sidebar ? 9 : 14
    }

    var inspectorHeaderSymbolSize: CGFloat {
        chrome == .sidebar ? 17 : 26
    }

    var inspectorHeaderTitleFont: Font {
        chrome == .sidebar ? .headline.weight(.semibold) : .title2.weight(.semibold)
    }

    var inspectorHeaderSubtitleFont: Font {
        chrome == .sidebar ? .subheadline : .title3
    }

    func canShare(_ entry: RemoteFileEntry) -> Bool {
        entry.type != .directory && onShare != nil
    }

    func canEditPermissions(_ entry: RemoteFileEntry) -> Bool {
        guard onEditPermissions != nil, entry.permissions != nil else { return false }
        return entry.type != .symlink
    }

    func showsPrimaryActions(for entry: RemoteFileEntry) -> Bool {
        canDownload(entry) || canShare(entry) || onRename != nil || onMove != nil || canEditPermissions(entry)
    }

    func modifiedLabel(for entry: RemoteFileEntry) -> String {
        guard let modifiedAt = entry.modifiedAt else { return "—" }
        return modifiedAt.formatted(date: .abbreviated, time: .shortened)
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
            return entry.metadataTypeLabel == RemoteFileType.file.displayName
                ? String(localized: "Document")
                : entry.metadataTypeLabel
        }
    }

    var previewBackground: Color {
        previewBackgroundColor
    }

    var sectionBackground: Color {
        sectionBackgroundColor
    }

    private var metadataLabelWidth: CGFloat {
        chrome == .sidebar ? 108 : 120
    }

    var showsPreviewTab: Bool {
        selectedEntry?.supportsPreview == true
    }

    var activeTab: InspectorTab {
        showsPreviewTab ? selectedTab : .metadata
    }

    var previewRequestID: String {
        guard activeTab == .content, let selectedEntry else { return "metadata" }
        return selectedEntry.path
    }

    func previewSizeLabel(for payload: RemoteFileViewerPayload) -> String? {
        guard let byteCount = payload.previewByteCount else { return nil }
        return RemoteFileByteCountFormatter.string(from: byteCount)
    }

    func presentMediaPreview(_ payload: RemoteFileViewerPayload) {
        guard let url = payload.previewFileURL else { return }
        presentedMediaPreview = PresentedMediaPreview(
            title: payload.entry.name,
            kind: payload.previewKind,
            url: url
        )
    }
}
