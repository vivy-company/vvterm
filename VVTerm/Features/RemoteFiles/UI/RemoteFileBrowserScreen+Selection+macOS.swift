#if os(macOS)
import AppKit
import SwiftUI

extension RemoteFileBrowserScreen {
    func platformCurrentPathDidChange() {
        cancelInlineEdit()
        platformState.selectedPaths.removeAll()
    }

    func platformSelectionTrackingPresentation<Content: View>(
        _ content: Content,
        snapshot: Snapshot
    ) -> some View {
        content
            .task(id: snapshot.selectedPath) {
                guard let entry = snapshot.selectedEntry else {
                    platformState.showsSelectionDetails = false
                    return
                }
                guard !platformState.showsSelectionDetails else { return }
                // A new inspector would cover the right side of the row before the second click.
                if entry.type == .directory || entry.type == .symlink {
                    do {
                        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
                    } catch { return }
                }
                platformState.showsSelectionDetails = true
            }
            .onChange(of: snapshot.listing.id) { _ in
                let nextSelection = platformState.selectedPaths.filter { snapshot.listing.row(for: $0) != nil }
                if nextSelection != platformState.selectedPaths {
                    platformState.selectedPaths = nextSelection
                }

                if let inlineRenamePath = platformState.inlineEditor?.renameEntryPath,
                   snapshot.listing.row(for: inlineRenamePath) == nil,
                   platformState.inlineEditor?.isSubmitting == false {
                    platformState.inlineEditor = nil
                }
            }
            .onChange(of: snapshot.selectedPath) { newValue in
                guard platformState.selectedPaths.count <= 1 else { return }

                guard let newValue, snapshot.listing.row(for: newValue) != nil else {
                    if !platformState.selectedPaths.isEmpty {
                        platformState.selectedPaths = []
                    }
                    return
                }

                if platformState.selectedPaths != [newValue] {
                    platformState.selectedPaths = [newValue]
                }
            }
    }

    func effectiveSelection(in snapshot: Snapshot) -> Set<String> {
        let visible = platformState.selectedPaths.filter { snapshot.listing.row(for: $0) != nil }
        if visible.isEmpty, let path = snapshot.selectedPath, snapshot.listing.row(for: path) != nil {
            return [path]
        }
        return visible
    }

    func handleSelectionChange(_ paths: Set<String>, in listing: RemoteFileListing) {
        platformState.selectedPaths = paths
        guard paths.count == 1, let path = paths.first, let entry = listing.entry(at: path) else {
            browser.clearViewer(for: fileTab)
            return
        }
        browser.focus(entry, in: fileTab)
    }
}
#endif
