import Foundation
import os.log

extension RemoteFileBrowserStore {
    func loadInitialPath(for server: Server, tab: RemoteFileTab, initialPath: String? = nil) async {
        guard tab.serverId == server.id, state(for: tab).directoryPhase == .notLoaded else { return }
        let candidates = initialDirectoryCandidates(for: server, tab: tab, initialPath: initialPath)
        await load(.initial(candidates: candidates), in: tab, server: server, requestID: beginDirectoryRequest(in: tab))
    }

    func loadDirectory(path: String, in tab: RemoteFileTab, server: Server) async {
        guard tab.serverId == server.id else { return }
        await load(.directory(path), in: tab, server: server, requestID: beginDirectoryRequest(in: tab))
    }

    /// Mark the request before Files appears so its initial load cannot replace the link.
    func openLinkedPath(_ path: String, in tab: RemoteFileTab, server: Server) {
        guard tab.serverId == server.id else { return }
        let requestID = beginDirectoryRequest(in: tab)
        linkedPathTasks[tab.id] = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.load(.link(path), in: tab, server: server, requestID: requestID)
            guard !Task.isCancelled else { return }
            self?.linkedPathTasks[tab.id] = nil
        }
    }

    func beginDirectoryRequest(in tab: RemoteFileTab) -> UUID {
        linkedPathTasks.removeValue(forKey: tab.id)?.cancel()
        capacityTasks.removeValue(forKey: tab.id)?.cancel()
        let requestID = UUID()
        cleanupPreviewArtifact(for: state(for: tab).viewerPayload)
        updateState(for: tab) { state in
            state.directoryPhase.begin(requestID: requestID)
            state.viewerPhase = .idle
        }
        return requestID
    }

    private func load(
        _ request: RemoteFileDirectoryRequest, in tab: RemoteFileTab, server: Server, requestID: UUID
    ) async {
        do {
            try await withRemoteFileService(for: server) { service in
                let snapshot = try await request.fetch(using: service)
                try await self.applyDirectorySnapshot(snapshot, to: tab, requestID: requestID, service: service)
            }
        } catch {
            guard var state = states[tab.id], state.serverId == tab.serverId else { return }
            if Task.isCancelled {
                if state.directoryPhase.cancel(requestID: requestID) { states[tab.id] = state }
                return
            }
            if case .link(let path) = request {
                guard state.directoryPhase.failLink(requestID: requestID, path: path, error: .map(error)) else { return }
            } else {
                guard state.directoryPhase.fail(requestID: requestID, error: .map(error)) else { return }
            }
            states[tab.id] = state
            logger.error("Directory load failed [error: \(LogPrivacy.errorClass(error), privacy: .public)]")
        }
    }

    func applyDirectorySnapshot(
        _ snapshot: RemoteFileDirectoryRequest.Snapshot, to tab: RemoteFileTab,
        requestID: UUID, service: any RemoteFileService
    ) async throws {
        let revealHidden = snapshot.file?.isHidden == true
        while let current = states[tab.id], current.serverId == tab.serverId,
              case .loading(let id, _) = current.directoryPhase, id == requestID {
            var options = current.listing.options
            if revealHidden { options.showHiddenFiles = true }
            let listing = await RemoteFileListing.prepare(snapshot.entries, options: options)

            // Keep edits made during sorting and discard results from replaced requests.
            guard var state = states[tab.id], state.serverId == tab.serverId else { return }
            try Task.checkCancellation()
            guard state.listing.options == current.listing.options else { continue }
            guard state.directoryPhase.complete(requestID: requestID) else { return }
            state.currentPath = snapshot.path
            state.listing = listing
            state.isDirectoryTruncated = snapshot.isTruncated
            state.filesystemStatus = nil
            if revealHidden { state.hasCustomizedHiddenFiles = true }
            if let file = snapshot.file { state.viewerPhase.select(path: file.path) }
            states[tab.id] = state
            persistState(for: tab.id)
            #if os(macOS)
            loadCapacity(at: snapshot.path, in: tab, service: service)
            #endif
            return
        }
    }

    #if os(macOS)
    // Only the Mac footer displays free space. Reuse the listing connection after publishing the rows.
    private func loadCapacity(at path: String, in tab: RemoteFileTab, service: any RemoteFileService) {
        capacityTasks[tab.id] = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let status = try? await service.fileSystemCapacity(at: path).status
            guard !Task.isCancelled, let self else { return }
            capacityTasks[tab.id] = nil
            guard let status, states[tab.id]?.currentPath == path else { return }
            updateExistingState(for: tab) { $0.filesystemStatus = status }
        }
    }
    #endif

    func listDirectories(
        at path: String,
        server: Server
    ) async throws -> [RemoteFileEntry] {
        let normalizedPath = RemoteFilePath.normalize(path)
        let entries = try await withRemoteFileService(for: server) { service in
            try await service.listDirectory(at: normalizedPath, maxEntries: RemoteFileDirectoryRequest.entryLimit)
        }
        return entries
            .filter { $0.type == .directory }
            .sortedForBrowser(using: .name, direction: .ascending)
    }

    func initialDirectoryCandidates(
        for server: Server,
        tab: RemoteFileTab,
        initialPath: String?
    ) -> [String] {
        let persistedPath = persistedState(for: tab.id).lastVisitedPath
        let workingDirectory = bestWorkingDirectory(for: server.id)
        var seenPaths = Set<String>()

        return [
            persistedPath,
            tab.lastKnownPath,
            initialPath,
            tab.seedPath,
            workingDirectory
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .map { RemoteFilePath.normalize($0) }
        .filter { seenPaths.insert($0).inserted }
    }

    func refresh(server: Server, tab: RemoteFileTab) async {
        guard tab.serverId == server.id else { return }
        if case .failedLink(let path, _) = state(for: tab).directoryPhase {
            openLinkedPath(path, in: tab, server: server)
            return
        }
        let targetPath = lastVisitedPath(for: tab)
            ?? bestWorkingDirectory(for: server.id)
            ?? "/"
        await loadDirectory(path: targetPath, in: tab, server: server)
    }

    func openBreadcrumb(_ breadcrumb: RemoteFileBreadcrumb, in tab: RemoteFileTab, server: Server) async {
        guard tab.serverId == server.id else { return }
        await loadDirectory(path: breadcrumb.path, in: tab, server: server)
    }

    func openDirectory(_ entry: RemoteFileEntry, in tab: RemoteFileTab, server: Server) async {
        guard tab.serverId == server.id else { return }
        await loadDirectory(path: entry.path, in: tab, server: server)
    }

    func activate(_ entry: RemoteFileEntry, in tab: RemoteFileTab, server: Server) async {
        guard tab.serverId == server.id else { return }

        switch entry.type {
        case .directory:
            await openDirectory(entry, in: tab, server: server)
        case .symlink:
            do {
                let resolvedEntry = try await withRemoteFileService(for: server) { service in
                    try await service.stat(at: entry.path)
                }
                if resolvedEntry.type == .directory {
                    await loadDirectory(path: entry.path, in: tab, server: server)
                } else {
                    focus(entry, in: tab)
                }
            } catch {
                focus(entry, in: tab)
            }
        case .file, .other:
            focus(entry, in: tab)
        }
    }

    func goUp(in tab: RemoteFileTab, server: Server) async {
        guard tab.serverId == server.id else { return }
        let currentPath = currentPath(for: tab)
        let parentPath = RemoteFilePath.parent(of: currentPath)
        guard parentPath != currentPath else { return }
        await loadDirectory(path: parentPath, in: tab, server: server)
    }
}
