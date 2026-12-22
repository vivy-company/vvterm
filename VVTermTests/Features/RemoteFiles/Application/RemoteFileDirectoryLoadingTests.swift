import Foundation
import Testing
@testable import VVTerm

@MainActor
struct RemoteFileDirectoryLoadingTests: RemoteFileTransferTestSupport {
    @Test
    func selectionReusesOrderingAndTheVisiblePathIndex() {
        let tab = RemoteFileTab(serverId: UUID())
        let store = RemoteFileBrowserStore(defaults: makeDefaults())
        let a = makeEntry(name: "a", path: "/a")
        let b = makeEntry(name: "b", path: "/b")
        let hidden = makeEntry(name: ".c", path: "/.c")
        store.updateState(for: tab) {
            $0.showHiddenFiles = false
            $0.entries = [b, hidden, a]
        }
        let listing = store.state(for: tab).listing
        #expect(listing.row(for: b.path) == 1)
        #expect(listing.entry(at: hidden.path) == nil)
        store.focus(b, in: tab)
        #expect(store.state(for: tab).listing === listing)
        store.updateSort(.name, direction: .descending, for: tab)
        #expect(store.state(for: tab).listing.row(for: b.path) == 0)
        store.setShowHiddenFiles(true, for: tab)
        #expect(store.state(for: tab).listing.entry(at: hidden.path) == hidden)
    }

    @Test
    func searchesNamesAndLinkTargetsWithoutDuplicatingRows() {
        let link = RemoteFileEntry(name: "alias", path: "/alias", type: .symlink, size: nil,
                                   modifiedAt: nil, permissions: nil, symlinkTarget: "/Documents")
        let text = makeEntry(name: "readme.txt", path: "/readme.txt")
        let listing = RemoteFileListing([text, link], options: .init(
            sort: .name, direction: .ascending, showHiddenFiles: false
        ))
        #expect(listing.matching("") == [link, text])
        #expect(listing.matching("DOC") == [link])
        #expect(listing.matching("ME") == [link, text])
        #expect(listing.matching("missing").isEmpty)
    }

    @Test
    func cancelledFirstLoadCanRetryAndRefreshKeepsItsRows() {
        for previous in [RemoteFileDirectoryPhase.notLoaded, .loaded] {
            var phase = previous
            let request = UUID()
            phase.begin(requestID: request)
            let stale = phase.cancel(requestID: UUID())
            #expect(!stale)
            #expect(phase.isLoading)
            let current = phase.cancel(requestID: request)
            #expect(current)
            #expect(phase == previous)
        }
    }

    @Test
    func folderRowsArePublishedBeforeCapacityAndUseTheSameService() async throws {
        let store = RemoteFileBrowserStore(defaults: makeDefaults())
        let tab = RemoteFileTab(serverId: UUID())
        let entry = makeEntry(name: "entry", path: "/docs/entry")
        let service = RecordingRemoteFileService(directoryContents: ["/docs": [entry]])
        let status = RemoteFileFilesystemStatus(blockSize: 512, totalBlocks: 3, freeBlocks: 2, availableBlocks: 1)
        service.capacity = { .known(status) }
        let request = store.beginDirectoryRequest(in: tab)
        let result = try await RemoteFileDirectoryRequest.directory("/docs/").fetch(using: service)
        #expect(service.capacityPaths.isEmpty)
        try await store.applyDirectorySnapshot(result, to: tab, requestID: request, service: service)
        #expect(store.displayedEntries(for: tab) == [entry])
        #expect(!store.isLoading(for: tab))
        #if os(macOS)
        await store.capacityTasks[tab.id]?.value
        #expect(service.capacityPaths == ["/docs"])
        #expect(store.filesystemStatus(for: tab) == status)
        #else
        #expect(service.capacityPaths.isEmpty)
        #endif
    }

    #if os(macOS)
    @Test
    func oldCapacityCannotReplaceARefreshOfTheSamePath() async throws {
        let store = RemoteFileBrowserStore(defaults: makeDefaults())
        let tab = RemoteFileTab(serverId: UUID())
        let service = RecordingRemoteFileService(directoryContents: [:])
        let gate = RemoteCopyDownloadGate()
        let status = RemoteFileFilesystemStatus(blockSize: 512, totalBlocks: 3, freeBlocks: 2, availableBlocks: 1)
        service.capacity = {
            await gate.wait()
            return .known(status)
        }
        let snapshot = RemoteFileDirectoryRequest.Snapshot(path: "/", entries: [], isTruncated: false)
        let first = store.beginDirectoryRequest(in: tab)
        try await store.applyDirectorySnapshot(snapshot, to: tab, requestID: first, service: service)
        let pending = try #require(store.capacityTasks[tab.id])
        await gate.waitUntilStarted()
        #expect(!store.isLoading(for: tab))
        service.capacity = { .unavailable }
        let second = store.beginDirectoryRequest(in: tab)
        #expect(pending.isCancelled)
        gate.open()
        try await store.applyDirectorySnapshot(snapshot, to: tab, requestID: second, service: service)
        await pending.value
        await store.capacityTasks[tab.id]?.value
        #expect(store.filesystemStatus(for: tab) == nil)
        #expect(store.capacityTasks[tab.id] == nil)
    }
    #endif
}
