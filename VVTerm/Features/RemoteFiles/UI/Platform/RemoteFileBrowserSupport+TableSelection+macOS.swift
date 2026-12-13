import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
import ObjectiveC.runtime

extension MacOSRemoteFileTableView.Coordinator {
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdatingSelection, !tableView.isHidden else { return }
        let selectedPaths: [String] = tableView.selectedRowIndexes.compactMap { index in
            guard case .entry(let entryIndex) = rowKind(for: index) else { return nil }
            return parent.entries[entryIndex].id
        }
        let selected = Set(selectedPaths)
        parent.onSelectionChange(selected, NSApp.currentEvent?.modifierFlags ?? [])
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let descriptor = tableView.sortDescriptors.first,
              let column = MacOSRemoteFileTableView.ColumnID(rawValue: descriptor.key ?? "") else { return }
        let direction: RemoteFileSortDirection = descriptor.ascending ? .ascending : .descending
        switch column {
        case .name:
            parent.onSortChange(.name, direction)
        case .modifiedAt:
            parent.onSortChange(.modifiedAt, direction)
        case .size:
            parent.onSortChange(.size, direction)
        case .kind:
            return
        }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard case .entry(let index) = rowKind(for: row) else { return nil }
        let entry = parent.entries[index]
        let delegate = MacOSRemoteFileTableView.FilePromiseDelegate(
            entry: entry,
            fileTypeIdentifier: parent.fileTypeIdentifier(entry),
            export: parent.exportEntry
        )
        promiseDelegates[delegate.id] = delegate
        return delegate.makeProvider()
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        let draggedEntries = rowIndexes.compactMap { index -> RemoteFileEntry? in
            guard case .entry(let entryIndex) = rowKind(for: index) else { return nil }
            return parent.entries[entryIndex]
        }
        parent.onBeginRemoteDrag(RemoteFileDragPayload(
            serverId: parent.serverId,
            entries: draggedEntries
        ))
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        parent.onEndRemoteDrag()
        promiseDelegates.removeAll()
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        retargetDrop(on: tableView, proposedRow: row, dropOperation: dropOperation)
        let destinationPath = destinationPath(
            for: currentDropRow,
            dropOperation: currentDropOperation
        )
        guard destinationPath != nil else { return [] }

        if let source = parent.activeRemoteDragPayload(), !source.entries.isEmpty {
            return source.serverId == parent.serverId ? .move : .copy
        }

        let fileURLs = info.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        return fileURLs.isEmpty ? [] : .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let destinationPath = destinationPath(
            for: currentDropRow,
            dropOperation: currentDropOperation
        ) else { return false }

        if let payload = parent.activeRemoteDragPayload(), !payload.entries.isEmpty {
            parent.onDropRemotePayload(payload, destinationPath)
            return true
        }

        let fileURLs = info.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        guard !fileURLs.isEmpty else { return false }
        parent.onUploadDroppedURLs(fileURLs, destinationPath)
        return true
    }

    @objc
    func handleDoubleAction(_ sender: Any?) {
        let row = tableView.clickedRow
        guard case .entry(let index) = rowKind(for: row) else { return }
        parent.onActivate(parent.entries[index])
    }

    private func destinationPath(for row: Int, dropOperation: NSTableView.DropOperation) -> String? {
        if row == -1 {
            return parent.currentPath
        }

        if dropOperation == .on, case .entry(let index) = rowKind(for: row) {
            let entry = parent.entries[index]
            return entry.type == .directory ? entry.path : nil
        }

        return parent.currentPath
    }

    private func retargetDrop(
        on tableView: NSTableView,
        proposedRow row: Int,
        dropOperation: NSTableView.DropOperation
    ) {
        guard let rowKind = rowKind(for: row) else {
            currentDropRow = -1
            currentDropOperation = .on
            tableView.setDropRow(-1, dropOperation: .on)
            return
        }

        guard case .entry(let index) = rowKind else {
            currentDropRow = -1
            currentDropOperation = .on
            tableView.setDropRow(-1, dropOperation: .on)
            return
        }

        let entry = parent.entries[index]
        if entry.type == .directory {
            currentDropRow = row
            currentDropOperation = .on
            tableView.setDropRow(row, dropOperation: .on)
        } else if dropOperation == .above {
            currentDropRow = -1
            currentDropOperation = .on
            tableView.setDropRow(-1, dropOperation: .on)
        } else {
            currentDropRow = row
            currentDropOperation = dropOperation
        }
    }

    func syncSelection() {
        let rowIndexes: IndexSet
        if let inlineCreateRowIndex {
            rowIndexes = IndexSet(integer: inlineCreateRowIndex)
        } else if parent.selectedPaths.isEmpty {
            rowIndexes = []
        } else {
            rowIndexes = IndexSet(
                parent.entries.enumerated().compactMap { index, entry in
                    guard parent.selectedPaths.contains(entry.id) else { return nil }
                    return displayRow(forEntryIndex: index)
                }
            )
        }
        guard tableView.selectedRowIndexes != rowIndexes else { return }
        isUpdatingSelection = true
        tableView.selectRowIndexes(rowIndexes, byExtendingSelection: false)
        isUpdatingSelection = false
    }

    func syncInlineEditorFocus() {
        let identity = inlineEditorIdentity
        guard let identity else {
            activeInlineEditorIdentity = nil
            return
        }

        guard let editRow = inlineEditingDisplayRow,
              let nameColumn = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(MacOSRemoteFileTableView.ColumnID.name.rawValue)) else {
            activeInlineEditorIdentity = identity
            return
        }

        tableView.scrollRowToVisible(editRow)
        tableView.layoutSubtreeIfNeeded()

        let columnIndex = tableView.column(withIdentifier: nameColumn.identifier)
        guard columnIndex >= 0,
              let cell = tableView.view(atColumn: columnIndex, row: editRow, makeIfNecessary: true) as? MacOSRemoteFileTableView.NameCellView else {
            activeInlineEditorIdentity = identity
            return
        }

        let shouldRestoreFocus = activeInlineEditorIdentity != identity || !cell.isEditingActive
        activeInlineEditorIdentity = identity

        if shouldRestoreFocus {
            cell.requestEditingFocus()
        }
    }

    func configureColumns() {
        tableView.tableColumns.forEach(tableView.removeTableColumn)

        tableView.addTableColumn(makeColumn(id: .name, title: String(localized: "Name"), width: 280, minWidth: 140))
        tableView.addTableColumn(makeColumn(id: .modifiedAt, title: String(localized: "Date Modified"), width: 200, minWidth: 120))
        tableView.addTableColumn(makeColumn(id: .size, title: String(localized: "Size"), width: 90, minWidth: 60))
        tableView.addTableColumn(makeColumn(id: .kind, title: String(localized: "Kind"), width: 150, minWidth: 90))
    }

    private func makeColumn(id: MacOSRemoteFileTableView.ColumnID, title: String, width: CGFloat, minWidth: CGFloat) -> NSTableColumn {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id.rawValue))
        column.title = title
        column.width = width
        column.minWidth = minWidth
        column.resizingMask = .autoresizingMask
        column.sortDescriptorPrototype = NSSortDescriptor(key: id.rawValue, ascending: sortAscending(for: id))
        return column
    }

    private func sortAscending(for column: MacOSRemoteFileTableView.ColumnID) -> Bool {
        switch column {
        case .name:
            return parent.sort == .name ? parent.sortDirection == .ascending : true
        case .modifiedAt:
            return parent.sort == .modifiedAt ? parent.sortDirection == .ascending : false
        case .size:
            return parent.sort == .size ? parent.sortDirection == .ascending : false
        case .kind:
            return true
        }
    }

    func applySortDescriptors() {
        guard let targetColumn = MacOSRemoteFileTableView.ColumnID(sort: parent.sort),
              let column = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(targetColumn.rawValue)) else {
            return
        }

        let targetDescriptor = NSSortDescriptor(
            key: targetColumn.rawValue,
            ascending: parent.sortDirection == .ascending
        )
        if tableView.sortDescriptors != [targetDescriptor] {
            tableView.sortDescriptors = [targetDescriptor]
        }
        column.sortDescriptorPrototype = targetDescriptor
    }

    func makeTextCell(
        tableView: NSTableView,
        identifier: NSUserInterfaceItemIdentifier,
        text: String,
        alignment: NSTextAlignment
    ) -> NSView {
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? MacOSRemoteFileTableView.TextCellView ?? MacOSRemoteFileTableView.TextCellView()
        cell.identifier = identifier
        cell.configure(text: text, alignment: alignment)
        return cell
    }

    func selectRowIfNeeded(_ row: Int) {
        guard row >= 0 else { return }
        if !tableView.selectedRowIndexes.contains(row) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    var inlineEditorIdentity: String? {
        if let parentPath = parent.inlineCreateFolderParentPath, parent.currentPath == parentPath {
            return "create:\(parentPath)"
        }
        if let inlineRenamePath = parent.inlineRenamePath {
            return "rename:\(inlineRenamePath)"
        }
        return nil
    }

    func resolveInlineCreateRowIndex() -> Int? {
        guard let parentPath = parent.inlineCreateFolderParentPath,
              parent.currentPath == parentPath else { return nil }

        let placeholder = RemoteFileEntry(
            name: parent.inlineProposedName,
            path: RemoteFilePath.appending(parent.inlineProposedName, to: parent.currentPath),
            type: .directory,
            size: nil,
            modifiedAt: nil,
            permissions: nil,
            symlinkTarget: nil
        )

        return parent.entries.insertionIndex(for: placeholder, using: parent.sort, direction: parent.sortDirection)
    }

    private var inlineEditingDisplayRow: Int? {
        if let inlineCreateRowIndex {
            return inlineCreateRowIndex
        }

        guard let inlineRenamePath = parent.inlineRenamePath,
              let entryIndex = parent.entries.firstIndex(where: { $0.path == inlineRenamePath }) else {
            return nil
        }

        return displayRow(forEntryIndex: entryIndex)
    }

    func rowKind(for row: Int) -> RowKind? {
        guard row >= 0, row < numberOfRows(in: tableView) else { return nil }

        if let inlineCreateRowIndex {
            if row == inlineCreateRowIndex {
                return .inlineCreatePlaceholder
            }
            return .entry(index: row > inlineCreateRowIndex ? row - 1 : row)
        }

        guard parent.entries.indices.contains(row) else { return nil }
        return .entry(index: row)
    }

    private func displayRow(forEntryIndex entryIndex: Int) -> Int {
        if let inlineCreateRowIndex, entryIndex >= inlineCreateRowIndex {
            return entryIndex + 1
        }
        return entryIndex
    }
}
#endif
