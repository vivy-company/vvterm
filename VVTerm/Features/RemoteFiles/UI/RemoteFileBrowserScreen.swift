import SwiftUI
import UniformTypeIdentifiers

struct RemoteFileBrowserScreen<ConnectionActions: View>: View {
    @ObservedObject var browser: RemoteFileBrowserStore
    @ObservedObject var operationCoordinator: RemoteFileOperationCoordinator
    let server: Server
    let fileTab: RemoteFileTab
    let initialPath: String?
    let isActive: Bool
    let connectionActions: ConnectionActions
    let onCurrentPathChange: @MainActor (String?) -> Void

    @Environment(\.colorScheme) var colorScheme
    @EnvironmentObject var appLockManager: AppLockManager
    @State var presentedPreviewPath: String?
    @State var presentation: RemoteFileBrowserPresentation?
    @State var isDropTargeted = false
    @StateObject var platformState = RemoteFileBrowserPlatformState()
    @StateObject var noticeHost = NoticeHostModel()

    struct Snapshot {
        let currentPath: String
        let breadcrumbs: [RemoteFileBreadcrumb]
        let listing: RemoteFileListing
        var entries: [RemoteFileEntry] { listing.entries }
        let selectedEntry: RemoteFileEntry?
        let viewerPayload: RemoteFileViewerPayload?
        let directoryError: RemoteFileBrowserError?
        let viewerError: RemoteFileBrowserError?
        let isLoadingDirectory: Bool
        let isLoadingViewer: Bool
        let isTruncated: Bool
        let selectedPath: String?
        let filesystemStatus: RemoteFileFilesystemStatus?
    }

    struct EmptyStateContent {
        let icon: String
        let title: String
        let message: String
    }

    init(
        browser: RemoteFileBrowserStore,
        server: Server,
        fileTab: RemoteFileTab,
        initialPath: String? = nil,
        isActive: Bool = true,
        @ViewBuilder connectionActions: () -> ConnectionActions,
        onCurrentPathChange: @escaping @MainActor (String?) -> Void = { _ in }
    ) {
        self.browser = browser
        self.server = server
        self.fileTab = fileTab
        self.initialPath = initialPath
        self.isActive = isActive
        self.connectionActions = connectionActions()
        self.onCurrentPathChange = onCurrentPathChange
        _operationCoordinator = ObservedObject(
            wrappedValue: browser.operationCoordinator(for: fileTab, server: server)
        )
    }

    var snapshot: Snapshot {
        let state = browser.state(for: fileTab)
        let viewerPayload = state.viewerPayload
        let selectedPath = state.selectedEntryPath ?? viewerPayload?.entry.path
        let selectedEntry = selectedPath.flatMap(state.listing.entry(at:)) ?? viewerPayload?.entry

        return Snapshot(
            currentPath: browser.currentPath(for: fileTab),
            breadcrumbs: state.breadcrumbs,
            listing: state.listing,
            selectedEntry: selectedEntry,
            viewerPayload: viewerPayload,
            directoryError: state.error,
            viewerError: state.viewerError,
            isLoadingDirectory: state.isLoadingDirectory,
            isLoadingViewer: state.isLoadingViewer,
            isTruncated: state.isDirectoryTruncated,
            selectedPath: selectedPath,
            filesystemStatus: state.filesystemStatus
        )
    }

    var initialLoadTaskID: String {
        "\(server.id.uuidString):\(fileTab.id.uuidString):\(initialPath ?? "")"
    }

    var remoteRowDropTypeIdentifiers: [String] {
        RemoteFileItemProviderAdapter.acceptedTypeIdentifiers
    }

    var body: some View {
        let snapshot = self.snapshot
        let base = fileNoticeHost {
            ZStack {
                platformContent(snapshot)

                if isDropTargeted {
                    RemoteFileDropOverlay()
                        .padding(20)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
        }
        .task(id: initialLoadTaskID) {
            await browser.loadInitialPath(for: server, tab: fileTab, initialPath: initialPath)
            presentDirectorySecurityApprovalIfNeeded()
        }
        .onAppear {
            onCurrentPathChange(browser.lastVisitedPath(for: fileTab))
            handlePendingToolbarCommand()
        }

        let withDownloadExport = downloadExportPresentation(base)
        let withSearch = platformSearchPresentation(withDownloadExport)
        let withDrop = platformDropPresentation(withSearch, snapshot: snapshot)
        let withRoutes = platformPresentation(withDrop)
            .alert(item: alertPresentationBinding) { route in
                alert(for: route)
            }

        let withPathTracking = withRoutes
        .onChange(of: snapshot.currentPath) { newValue in
            onCurrentPathChange(newValue)
            if case .createFolder(let draft) = presentation,
               draft.destinationPath != newValue {
                resetNewFolderPrompt()
            }
            platformCurrentPathDidChange()
        }

        let withToolbarCommands = withPathTracking
        .onChange(of: isActive) { active in
            if active { handlePendingToolbarCommand() }
        }
        .onChange(of: browser.pendingToolbarCommand?.id) { _ in
            handlePendingToolbarCommand()
        }

        let withSecurityObservation = platformSelectionTrackingPresentation(
            withToolbarCommands,
            snapshot: snapshot
        )
            .onChange(of: snapshot.directoryError) { _ in
                presentDirectorySecurityApprovalIfNeeded()
            }
            .onChange(of: snapshot.viewerError) { _ in
                presentViewerSecurityApprovalIfNeeded()
            }

        securityApprovalPresentation(withSecurityObservation)
    }

    @ViewBuilder
    func fileNoticeHost<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        NoticeHost(
            topBanner: noticeHost.topBanner,
            bottomOperations: noticeHost.bottomOperations + operationNotices,
            bottomInsetBehavior: .contentBottom
        ) {
            content()
        }
    }

    @ViewBuilder
    func downloadExportPresentation<Content: View>(_ content: Content) -> some View {
        if #available(iOS 17, macOS 14, *) {
            content.fileExporter(
                isPresented: downloadExporterBinding,
                document: downloadExportDocument,
                contentTypes: [.data],
                defaultFilename: downloadExportFilename,
                onCompletion: handleDownloadExportCompletion,
                onCancellation: handleDownloadExportCancellation
            )
        } else {
            content.fileExporter(
                isPresented: downloadExporterBinding,
                document: downloadExportDocument,
                contentType: .data,
                defaultFilename: downloadExportFilename,
                onCompletion: handleDownloadExportCompletion
            )
        }
    }

    var downloadExporterBinding: Binding<Bool> {
        Binding(
            get: { isActive && presentation?.isDownloadExport == true },
            set: { isPresented in
                if !isPresented, presentation?.isDownloadExport == true {
                    handleDownloadExportCancellation()
                }
            }
        )
    }

    var downloadExportDocument: RemoteFileDownloadDocument? {
        guard case .downloadExport(let export) = presentation else { return nil }
        return export.document
    }

    var downloadExportFilename: String {
        guard case .downloadExport(let export) = presentation else { return "" }
        return export.filename
    }

    @MainActor
    func copyPathToClipboard(_ path: String) {
        Clipboard.copy(path)
        noticeHost.show(
            NoticeItem(
                id: UUID().uuidString,
                lane: .topBanner,
                level: .success,
                leading: .icon("checkmark.circle.fill"),
                message: String(localized: "Path copied to clipboard."),
                lifetime: .autoDismiss(.seconds(1.5))
            )
        )
    }
}
