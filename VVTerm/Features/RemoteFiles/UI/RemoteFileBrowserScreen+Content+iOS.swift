import SwiftUI
#if os(iOS)
import Combine
import UIKit

extension RemoteFileBrowserScreen {
    @ViewBuilder
    func browserContent(_ snapshot: Snapshot) -> some View {
        let displayedEntries = filteredEntries(snapshot)
        let emptyState = makeEmptyStateContent(snapshot, displayedEntries: displayedEntries)

        ZStack {
            if emptyState == nil {
                List {
                    ForEach(displayedEntries) { entry in
                        Button {
                            handleIOSEntryTap(entry)
                        } label: {
                            RemoteFileRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                        .onDrag {
                            dragItemProvider(for: entry)
                        }
                        .onDrop(of: remoteRowDropTypeIdentifiers, isTargeted: nil) { providers in
                            handleFolderDrop(providers, to: entry)
                        }
                        .contextMenu {
                            entryActionMenu(entry)
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                    }
                }
                .refreshable {
                    await browser.refresh(server: server, tab: fileTab)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Color.clear)
            }

            if let emptyState {
                Group {
                    if emptyState.icon == "spinner" {
                        RemoteFileLoadingState(
                            title: emptyState.title,
                            message: emptyState.message
                        )
                    } else {
                        RemoteFileEmptyState(
                            icon: emptyState.icon,
                            title: emptyState.title,
                            message: emptyState.message
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .padding(.horizontal, 24)
            }
        }
        .background(Color.clear)
        .navigationDestination(isPresented: previewBinding) {
            fileNoticeHost {
                RemoteFileInspectorView(
                    selectedEntry: snapshot.selectedEntry,
                    viewerPayload: snapshot.viewerPayload,
                    isLoadingViewer: snapshot.isLoadingViewer,
                    viewerError: snapshot.viewerError,
                    directoryError: snapshot.directoryError,
                    chrome: .sheet,
                    backgroundColor: Color(UIColor.systemGroupedBackground),
                    previewBackgroundColor: Color(UIColor.secondarySystemGroupedBackground),
                    sectionBackgroundColor: Color(UIColor.secondarySystemGroupedBackground),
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
                        presentation = .delete(entry)
                    },
                    onClose: nil,
                    onSaveText: { entry, text in
                        try await browser.saveTextPreview(text, for: entry, in: fileTab, server: server)
                    }
                )
                .navigationTitle(snapshot.selectedEntry?.name ?? snapshot.viewerPayload?.entry.name ?? String(localized: "Preview"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        if let entry = snapshot.selectedEntry ?? snapshot.viewerPayload?.entry {
                            Menu {
                                inspectorActionMenu(entry)
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                        }
                    }
                }
            }
        }
        .toolbar {
            if #available(iOS 27.1, *) {
                AdaptiveActionsToolbar { browserMenu() }
            } else {
                ToolbarItem(placement: .topBarTrailing) { browserMenu() }
            }
        }
        .onChange(of: snapshot.currentPath) { _ in
            platformState.searchQuery = ""
        }
    }

    var previewBinding: Binding<Bool> {
        Binding(
            get: { presentedPreviewPath != nil },
            set: { isPresented in
                if !isPresented {
                    presentedPreviewPath = nil
                }
            }
        )
    }

    func handleIOSEntryTap(_ entry: RemoteFileEntry) {
        Task {
            await browser.activate(entry, in: fileTab, server: server)
            if browser.selectedEntryPath(for: fileTab) == entry.path {
                await MainActor.run {
                    presentedPreviewPath = entry.path
                }
            }
        }
    }

    func filteredEntries(_ snapshot: Snapshot) -> [RemoteFileEntry] {
        guard !trimmedSearchQuery.isEmpty else { return snapshot.entries }

        return snapshot.entries.filter { entry in
            entry.name.localizedCaseInsensitiveContains(trimmedSearchQuery)
                || (entry.symlinkTarget?.localizedCaseInsensitiveContains(trimmedSearchQuery) ?? false)
        }
    }

    var trimmedSearchQuery: String {
        platformState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func makeEmptyStateContent(
        _ snapshot: Snapshot,
        displayedEntries: [RemoteFileEntry]
    ) -> EmptyStateContent? {
        if let error = snapshot.directoryError {
            return EmptyStateContent(
                icon: "exclamationmark.triangle.fill",
                title: String(localized: "Browser Error"),
                message: error.errorDescription ?? error.localizedDescription
            )
        }

        if snapshot.isLoadingDirectory && snapshot.entries.isEmpty {
            return EmptyStateContent(
                icon: "spinner",
                title: String(localized: "Loading Files"),
                message: String(localized: "Fetching the contents of this remote directory.")
            )
        }

        if displayedEntries.isEmpty && !snapshot.isLoadingDirectory {
            guard !trimmedSearchQuery.isEmpty else {
                return EmptyStateContent(
                    icon: "folder",
                    title: String(localized: "Empty Folder"),
                    message: String(localized: "This remote folder does not contain any files yet.")
                )
            }

            return EmptyStateContent(
                icon: "magnifyingglass",
                title: String(localized: "No Results"),
                message: String(
                    format: String(localized: "No items match \"%@\"."),
                    trimmedSearchQuery
                )
            )
        }

        return nil
    }

    func browserMenu() -> some View {
        Menu {
            Button {
                Task { await browser.goUp(in: fileTab, server: server) }
            } label: {
                Label("Up", systemImage: "arrow.turn.up.left")
            }
            .disabled(snapshot.currentPath == "/")
            .accessibilityIdentifier("vvterm.files.up")
            Button {
                beginUpload(to: snapshot.currentPath)
            } label: {
                Label("Upload", systemImage: "arrow.up.doc")
            }
            Button {
                beginCreateFolder(in: snapshot.currentPath)
            } label: {
                Label("New Folder", systemImage: "folder.badge.plus")
            }
            Button {
                copyPathToClipboard(snapshot.currentPath)
            } label: {
                Label("Copy Path", systemImage: "document.on.document")
            }
            Divider()
            Toggle(
                String(localized: "Show Hidden Files"),
                isOn: Binding(
                    get: { browser.showHiddenFiles(for: fileTab) },
                    set: { browser.setShowHiddenFiles($0, for: fileTab) }
                )
            )

            Picker(
                String(localized: "Sort"),
                selection: Binding(
                    get: { browser.sort(for: fileTab) },
                    set: { browser.updateSort($0, for: fileTab) }
                )
            ) {
                ForEach(RemoteFileSort.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            Divider()
            connectionActions
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .labelStyle(.iconOnly)
        .accessibilityIdentifier("vvterm.terminal.moreMenu")
    }
}
#endif
