#if os(macOS)
import AppKit
import UniformTypeIdentifiers

extension MacOSRemoteFileTableView.Coordinator {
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
}
#endif
