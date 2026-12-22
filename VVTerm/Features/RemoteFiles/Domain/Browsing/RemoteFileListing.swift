import Foundation

/// One immutable set of visible rows per directory or ordering change.
/// Selection and transfer updates share the same rows and path index.
nonisolated final class RemoteFileListing: Identifiable, Sendable {
    struct Options: Equatable, Sendable {
        var sort: RemoteFileSort
        var direction: RemoteFileSortDirection
        var showHiddenFiles: Bool
    }

    let source: [RemoteFileEntry]
    let options: Options
    let entries: [RemoteFileEntry]
    private let rows: [String: Int]

    init(_ source: [RemoteFileEntry], options: Options) {
        self.source = source
        self.options = options
        let visible = options.showHiddenFiles ? source : source.filter { !$0.isHidden }
        entries = visible.sortedForBrowser(using: options.sort, direction: options.direction)
        var index = Dictionary<String, Int>(minimumCapacity: entries.count)
        // Keep the first match even if a remote listing repeats a path.
        for (row, entry) in entries.enumerated() {
            if index[entry.path] == nil { index[entry.path] = row }
        }
        rows = index
    }

    @concurrent
    static func prepare(_ source: [RemoteFileEntry], options: Options) async -> RemoteFileListing {
        RemoteFileListing(source, options: options)
    }

    func row(for path: String) -> Int? { rows[path] }

    func entry(at path: String) -> RemoteFileEntry? {
        rows[path].map { entries[$0] }
    }

    func matching(_ query: String) -> [RemoteFileEntry] {
        guard !query.isEmpty else { return entries }
        return entries.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.symlinkTarget?.localizedCaseInsensitiveContains(query) == true
        }
    }
}
