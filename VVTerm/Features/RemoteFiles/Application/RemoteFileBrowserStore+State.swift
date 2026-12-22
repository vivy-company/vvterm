import Foundation

extension RemoteFileBrowserStore {
    struct BrowserState: Sendable {
        let serverId: UUID
        var currentPath: String?
        var listing: RemoteFileListing
        var entries: [RemoteFileEntry] {
            get { listing.source }
            set { listing = RemoteFileListing(newValue, options: listing.options) }
        }
        var sort: RemoteFileSort { listing.options.sort }
        var sortDirection: RemoteFileSortDirection { listing.options.direction }
        var showHiddenFiles: Bool {
            get { listing.options.showHiddenFiles }
            set {
                guard newValue != showHiddenFiles else { return }
                var options = listing.options
                options.showHiddenFiles = newValue
                listing = RemoteFileListing(entries, options: options)
            }
        }
        var hasCustomizedHiddenFiles: Bool
        var directoryPhase: RemoteFileDirectoryPhase
        var viewerPhase: RemoteFileViewerPhase
        var isDirectoryTruncated: Bool
        var filesystemStatus: RemoteFileFilesystemStatus?

        init(serverId: UUID, persisted: RemoteFileBrowserPersistedState) {
            self.serverId = serverId
            currentPath = persisted.lastVisitedPath.map { RemoteFilePath.normalize($0) }
            listing = RemoteFileListing([], options: .init(
                sort: persisted.sort, direction: persisted.sortDirection, showHiddenFiles: persisted.showHiddenFiles
            ))
            hasCustomizedHiddenFiles = persisted.hasCustomizedHiddenFiles
            directoryPhase = .notLoaded
            viewerPhase = .idle
            isDirectoryTruncated = false
            filesystemStatus = nil
        }

        mutating func setSort(_ sort: RemoteFileSort, direction: RemoteFileSortDirection) {
            guard sort != self.sort || direction != sortDirection else { return }
            listing = RemoteFileListing(entries, options: .init(
                sort: sort, direction: direction, showHiddenFiles: showHiddenFiles
            ))
        }

        var breadcrumbs: [RemoteFileBreadcrumb] {
            guard let currentPath else { return [] }
            return RemoteFilePath.breadcrumbs(for: currentPath)
        }

        var hasLoadedDirectory: Bool { directoryPhase.hasLoadedDirectory }
        var isLoadingDirectory: Bool { directoryPhase.isLoading }
        var isLoadingViewer: Bool { viewerPhase.isLoading }
        var error: RemoteFileBrowserError? { directoryPhase.error }
        var viewerError: RemoteFileBrowserError? { viewerPhase.error }
        var viewerPayload: RemoteFileViewerPayload? { viewerPhase.payload }
        var selectedEntryPath: String? { viewerPhase.selectedEntryPath }
    }
}
