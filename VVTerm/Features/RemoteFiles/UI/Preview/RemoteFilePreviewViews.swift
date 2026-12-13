import AVKit
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct RemoteFileInspectorView: View {
    enum Chrome {
        case sidebar
        case sheet
    }

    enum InspectorTab: String, CaseIterable, Identifiable {
        case metadata
        case content

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .metadata:
                return "Metadata"
            case .content:
                return "Preview"
            }
        }
    }

    let selectedEntry: RemoteFileEntry?
    let viewerPayload: RemoteFileViewerPayload?
    let isLoadingViewer: Bool
    let viewerError: RemoteFileBrowserError?
    let directoryError: RemoteFileBrowserError?
    let chrome: Chrome
    let backgroundColor: Color
    let previewBackgroundColor: Color
    let sectionBackgroundColor: Color
    let onLoadPreview: ((RemoteFileEntry) -> Void)?
    let onDownloadPreview: ((RemoteFileEntry) -> Void)?
    let onDownload: ((RemoteFileEntry) -> Void)?
    let onShare: ((RemoteFileEntry) -> Void)?
    let onRename: ((RemoteFileEntry) -> Void)?
    let onMove: ((RemoteFileEntry) -> Void)?
    let onEditPermissions: ((RemoteFileEntry) -> Void)?
    let onDelete: ((RemoteFileEntry) -> Void)?
    let onClose: (() -> Void)?
    let onSaveText: ((RemoteFileEntry, String) async throws -> Void)?

    @State private(set) var selectedTab: InspectorTab = .metadata
    @State var editableText = ""
    @State var isEditingText = false
    @State var isSavingText = false
    @State var textSaveErrorMessage: String?
    @State var presentedMediaPreview: PresentedMediaPreview?

    var body: some View {
        Group {
            if chrome == .sidebar {
                sidebarInspectorContent
            } else {
                sheetInspectorContent
            }
        }
        .background(backgroundColor)
        .onChange(of: selectedEntry?.path) { _ in
            selectedTab = .metadata
            isEditingText = false
            isSavingText = false
            textSaveErrorMessage = nil
            editableText = viewerPayload?.textPreview ?? ""
        }
        .onChange(of: selectedEntry?.supportsPreview) { supportsPreview in
            if supportsPreview != true {
                selectedTab = .metadata
            }
        }
        .onChange(of: viewerPayload?.textPreview) { newValue in
            guard !isEditingText else { return }
            editableText = newValue ?? ""
        }
        .task(id: previewRequestID) {
            guard activeTab == .content, let selectedEntry, selectedEntry.supportsPreview else { return }
            guard viewerPayload?.entry.path != selectedEntry.path else { return }
            guard !isLoadingViewer else { return }
            guard viewerError == nil else { return }
            onLoadPreview?(selectedEntry)
        }
        .alert(String(localized: "Unable to Save"), isPresented: textSaveErrorBinding) {
            Button(String(localized: "OK"), role: .cancel) {
                textSaveErrorMessage = nil
            }
        } message: {
            Text(textSaveErrorMessage ?? "")
        }
        .sheet(item: $presentedMediaPreview) { item in
            RemoteFileExpandedMediaPreview(item: item)
                .adaptiveSoftScrollEdges()
        }
    }

    @ViewBuilder
    private var sidebarInspectorContent: some View {
        if let selectedEntry {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: chrome == .sidebar ? 12 : 16) {
                    inspectorHeader(for: selectedEntry)
                    if showsPreviewTab {
                        inspectorTabs
                    }
                }
                .padding(chrome == .sidebar ? 12 : 16)
                .frame(maxWidth: .infinity, alignment: .leading)

                if activeTab == .metadata {
                    Form {
                        metadataFormSection(for: selectedEntry)
                    }
                    .formStyle(.grouped)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .scrollContentBackground(.hidden)
                    .background(backgroundColor)
                } else {
                    ScrollView {
                        previewContent(for: selectedEntry)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if chrome == .sidebar, onClose != nil {
                        HStack {
                            Spacer(minLength: 0)
                            closeInspectorButton
                        }
                    }

                    if let directoryError {
                        RemoteFileEmptyState(
                            icon: "exclamationmark.triangle.fill",
                            title: String(localized: "Preview Unavailable"),
                            message: directoryError.errorDescription ?? directoryError.localizedDescription
                        )
                    } else {
                        RemoteFileEmptyState(
                            icon: "doc.text.magnifyingglass",
                            title: String(localized: "Select an Item"),
                            message: String(localized: "Choose a file or folder to inspect its metadata.")
                        )
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var sheetInspectorContent: some View {
        VStack(spacing: 0) {
            if selectedEntry != nil, showsPreviewTab {
                inspectorTabs
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 4)
            }

            Form {
                if let selectedEntry {
                    if activeTab == .metadata {
                        metadataFormSection(for: selectedEntry)

                        if showsPrimaryActions(for: selectedEntry) {
                            primaryActionsFormSection(for: selectedEntry)
                        }

                        if onDelete != nil {
                            deleteFormSection(for: selectedEntry)
                        }
                    } else {
                        previewFormSection(for: selectedEntry)
                    }
                } else if let directoryError {
                    Section {
                        inspectorStatusMessage(
                            title: String(localized: "Preview Unavailable"),
                            message: directoryError.errorDescription ?? directoryError.localizedDescription,
                            systemImage: "exclamationmark.triangle.fill"
                        )
                    }
                } else {
                    Section {
                        inspectorStatusMessage(
                            title: String(localized: "Select an Item"),
                            message: String(localized: "Choose a file or folder to inspect its metadata."),
                            systemImage: "doc.text.magnifyingglass"
                        )
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(backgroundColor)
        }
        .background(backgroundColor)
    }

    private var inspectorTabs: some View {
        HStack(spacing: 4) {
            ForEach(InspectorTab.allCases) { tab in
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        selectedTab = tab
                    }
                } label: {
                    Text(tab.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(selectedTab == tab ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .frame(height: 36)
                        .background(
                            selectedTab == tab ? Color.primary.opacity(0.18) : Color.clear,
                            in: Capsule(style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.08))
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
        )
        .frame(maxWidth: .infinity)
    }
}
