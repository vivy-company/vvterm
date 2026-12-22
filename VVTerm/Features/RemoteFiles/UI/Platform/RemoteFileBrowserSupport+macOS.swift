import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
import ObjectiveC.runtime

struct RemoteFileSharePicker: NSViewRepresentable {
    let item: RemoteFileShareItem
    let onComplete: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onComplete: onComplete)
    }

    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.presentIfNeeded(item: item, from: nsView)
    }

    @MainActor
    final class Coordinator: NSObject, NSSharingServicePickerDelegate, NSSharingServiceDelegate {
        private let onComplete: () -> Void
        private var activeItemID: UUID?
        private var activePicker: NSSharingServicePicker?
        private var activeService: NSSharingService?
        private var didFinish = false

        init(onComplete: @escaping () -> Void) {
            self.onComplete = onComplete
        }

        func presentIfNeeded(item: RemoteFileShareItem, from view: NSView) {
            guard activeItemID != item.id else { return }

            activeItemID = item.id
            didFinish = false

            let picker = NSSharingServicePicker(items: [item.sourceURL])
            picker.delegate = self
            activePicker = picker

            DispatchQueue.main.async { [weak view] in
                guard let view else { return }
                picker.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
            }
        }

        func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
            guard let service else {
                finish()
                return
            }

            activeService = service
            service.delegate = self
        }

        func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
            finish()
        }

        func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
            finish()
        }

        private func finish() {
            guard !didFinish else { return }
            didFinish = true
            activePicker = nil
            activeService = nil
            activeItemID = nil
            onComplete()
        }
    }
}

@MainActor
final class MacOSMenuActionTarget: NSObject {
    let actionHandler: () -> Void

    init(actionHandler: @escaping () -> Void) {
        self.actionHandler = actionHandler
    }

    @objc
    func performAction(_ sender: Any?) {
        actionHandler()
    }
}

struct MacOSRemoteFileTableView: NSViewRepresentable {
    let isActive: Bool
    let entries: [RemoteFileEntry]
    let currentPath: String
    let selectedPaths: Set<String>
    let sort: RemoteFileSort
    let sortDirection: RemoteFileSortDirection
    let inlineCreateFolderParentPath: String?
    let inlineRenamePath: String?
    let inlineProposedName: String
    let isInlineSubmitting: Bool
    let onSelectionChange: @MainActor (Set<String>, NSEvent.ModifierFlags) -> Void
    let onActivate: @MainActor (RemoteFileEntry) -> Void
    let onSortChange: @MainActor (RemoteFileSort, RemoteFileSortDirection) -> Void
    let onUploadDroppedURLs: @MainActor ([URL], String) -> Void
    let onDropRemotePayload: @MainActor (RemoteFileDragPayload, String) -> Void
    let onBeginRemoteDrag: @MainActor (RemoteFileDragPayload) -> Void
    let onEndRemoteDrag: @MainActor () -> Void
    let activeRemoteDragPayload: @MainActor () -> RemoteFileDragPayload?
    let menuForEntry: @MainActor (RemoteFileEntry) -> NSMenu
    let menuForBackground: @MainActor () -> NSMenu
    let exportEntry: @MainActor (RemoteFileEntry, URL) async throws -> Void
    let fileTypeIdentifier: (RemoteFileEntry) -> String
    let kindLabel: (RemoteFileEntry) -> String
    let onSubmitInlineEdit: @MainActor (String) -> Void
    let onCancelInlineEdit: @MainActor () -> Void
    let serverId: UUID

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeScrollView()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        enum RowKind {
            case inlineCreatePlaceholder
            case entry(index: Int)
        }

        struct TableRenderState: Equatable {
            let entries: [RemoteFileEntry]
            let currentPath: String
            let sort: RemoteFileSort
            let sortDirection: RemoteFileSortDirection
            let inlineCreateFolderParentPath: String?
            let inlineRenamePath: String?
            let inlineProposedName: String
            let isInlineSubmitting: Bool

            init(parent: MacOSRemoteFileTableView) {
                entries = parent.entries
                currentPath = parent.currentPath
                sort = parent.sort
                sortDirection = parent.sortDirection
                inlineCreateFolderParentPath = parent.inlineCreateFolderParentPath
                inlineRenamePath = parent.inlineRenamePath
                inlineProposedName = parent.inlineProposedName
                isInlineSubmitting = parent.isInlineSubmitting
            }
        }

        var parent: MacOSRemoteFileTableView
        let tableView = RemoteFileTableView()
        private let scrollView = NSScrollView()
        var isUpdatingSelection = false
        var promiseDelegates: [UUID: FilePromiseDelegate] = [:]
        var currentDropRow: Int = -1
        var currentDropOperation: NSTableView.DropOperation = .on
        var activeInlineEditorIdentity: String?
        private var lastRenderedState: TableRenderState?

        var inlineCreateRowIndex: Int?

        init(_ parent: MacOSRemoteFileTableView) {
            self.parent = parent
        }

        func makeScrollView() -> NSScrollView {
            scrollView.hasVerticalScroller = true
            scrollView.hasHorizontalScroller = false
            scrollView.autohidesScrollers = true
            scrollView.borderType = .noBorder
            scrollView.drawsBackground = false
            scrollView.documentView = tableView

            tableView.headerView = NSTableHeaderView()
            tableView.usesAlternatingRowBackgroundColors = false
            tableView.allowsMultipleSelection = true
            tableView.allowsColumnReordering = false
            tableView.allowsColumnResizing = true
            tableView.allowsTypeSelect = true
            tableView.focusRingType = .none
            tableView.style = .inset
            tableView.rowHeight = 32
            tableView.intercellSpacing = NSSize(width: 8, height: 0)
            tableView.backgroundColor = .clear
            tableView.selectionHighlightStyle = .regular
            tableView.draggingDestinationFeedbackStyle = .regular
            tableView.delegate = self
            tableView.dataSource = self
            tableView.menuProvider = { [weak self] row in
                guard let self else { return nil }
                if let row, let rowKind = self.rowKind(for: row) {
                    switch rowKind {
                    case .inlineCreatePlaceholder:
                        return self.parent.menuForBackground()
                    case .entry(let index):
                        let entry = self.parent.entries[index]
                        self.selectRowIfNeeded(row)
                        return self.parent.menuForEntry(entry)
                    }
                }
                return self.parent.menuForBackground()
            }
            tableView.onSelectAll = { [weak self] in
                guard let self else { return }
                let allPaths = Set(self.parent.entries.map(\.id))
                self.parent.onSelectionChange(allPaths, [])
            }
            tableView.target = self
            tableView.doubleAction = #selector(handleDoubleAction(_:))
            let draggedTypes = Array(
                Set(NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) } + [.fileURL])
            )
            tableView.registerForDraggedTypes(draggedTypes)
            tableView.setDraggingSourceOperationMask([.copy], forLocal: false)
            tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: true)

            configureColumns()
            applySortDescriptors()

            return scrollView
        }

        func update(_ next: MacOSRemoteFileTableView) {
            // Keep the data source consistent with the last reload until the table is visible.
            guard next.isActive else {
                if !tableView.isHidden { tableView.isHidden = true }
                return
            }
            parent = next
            let renderState = TableRenderState(parent: parent)
            let directoryChanged = lastRenderedState?.currentPath != renderState.currentPath
            let shouldReloadData = lastRenderedState != renderState
            lastRenderedState = renderState

            if shouldReloadData {
                inlineCreateRowIndex = resolveInlineCreateRowIndex()
                tableView.reloadData()
                applySortDescriptors()
                if directoryChanged, tableView.numberOfRows > 0 {
                    tableView.scrollRowToVisible(0)
                }
            }

            if tableView.isHidden { tableView.isHidden = false }
            syncSelection()
            if shouldReloadData || inlineEditorIdentity != nil {
                tableView.layoutSubtreeIfNeeded()
            }
            syncInlineEditorFocus()
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            parent.entries.count + (inlineCreateRowIndex == nil ? 0 : 1)
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            switch rowKind(for: row) {
            case .inlineCreatePlaceholder:
                return 30
            case .entry(let index):
                let entry = parent.entries[index]
                return entry.type == .symlink && entry.symlinkTarget != nil ? 38 : 30
            case .none:
                return 30
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, let rowKind = rowKind(for: row) else { return nil }

            switch ColumnID(rawValue: tableColumn.identifier.rawValue) {
            case .name:
                let view = tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? NameCellView
                    ?? NameCellView()
                view.identifier = tableColumn.identifier
                switch rowKind {
                case .inlineCreatePlaceholder:
                    view.configureInlineEditing(
                        iconName: "folder.fill",
                        iconTintColor: .systemBlue,
                        title: parent.inlineProposedName.isEmpty ? String(localized: "New Folder") : parent.inlineProposedName,
                        subtitle: "",
                        proposedName: parent.inlineProposedName,
                        isSubmitting: parent.isInlineSubmitting,
                        onSubmit: parent.onSubmitInlineEdit,
                        onCancel: parent.onCancelInlineEdit
                    )
                case .entry(let index):
                    let entry = parent.entries[index]
                    if parent.inlineRenamePath == entry.path {
                        view.configureInlineEditing(
                            iconName: entry.iconName,
                            iconTintColor: entry.type == .directory ? .systemBlue : .secondaryLabelColor,
                            title: entry.name,
                            subtitle: entry.type == .symlink ? (entry.symlinkTarget ?? "") : "",
                            proposedName: parent.inlineProposedName,
                            isSubmitting: parent.isInlineSubmitting,
                            onSubmit: parent.onSubmitInlineEdit,
                            onCancel: parent.onCancelInlineEdit
                        )
                    } else {
                        view.configure(entry: entry)
                    }
                }
                return view
            case .modifiedAt:
                guard case .entry(let index) = rowKind else {
                    return makeTextCell(
                        tableView: tableView,
                        identifier: tableColumn.identifier,
                        text: "",
                        alignment: .left
                    )
                }
                let entry = parent.entries[index]
                return makeTextCell(
                    tableView: tableView,
                    identifier: tableColumn.identifier,
                    text: entry.modifiedAt?.formatted(date: .abbreviated, time: .shortened) ?? "—",
                    alignment: .left
                )
            case .size:
                guard case .entry(let index) = rowKind else {
                    return makeTextCell(
                        tableView: tableView,
                        identifier: tableColumn.identifier,
                        text: "",
                        alignment: .right
                    )
                }
                let entry = parent.entries[index]
                let sizeText = entry.type == .directory || entry.size == nil
                    ? "—"
                    : RemoteFileByteCountFormatter.string(from: entry.size ?? 0)
                return makeTextCell(
                    tableView: tableView,
                    identifier: tableColumn.identifier,
                    text: sizeText,
                    alignment: .right
                )
            case .kind:
                guard case .entry(let index) = rowKind else {
                    return makeTextCell(
                        tableView: tableView,
                        identifier: tableColumn.identifier,
                        text: "",
                        alignment: .left
                    )
                }
                let entry = parent.entries[index]
                return makeTextCell(
                    tableView: tableView,
                    identifier: tableColumn.identifier,
                    text: parent.kindLabel(entry),
                    alignment: .left
                )
            case .none:
                return nil
            }
        }
    }
}
#endif
