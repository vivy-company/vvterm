import Foundation
import Combine
import os.log

extension ServerStateStore {
    func applyRemoteChanges(
        _ changes: ServerRemoteChanges,
        canReplaceLocalState: Bool = true
    ) {
        if changes.isFullFetch && canReplaceLocalState {
            replaceCollections(
                servers: dedupedServers(from: changes.servers),
                workspaces: dedupedWorkspaces(from: changes.workspaces)
            )
            return
        }

        var workspaceMap = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0) })
        for workspace in changes.workspaces {
            workspaceMap[workspace.id] = workspace
        }
        for workspaceID in changes.deletedWorkspaceIDs {
            workspaceMap[workspaceID] = nil
        }

        var serverMap = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0) })
        for server in changes.servers {
            serverMap[server.id] = server
        }
        for serverID in changes.deletedServerIDs {
            serverMap[serverID] = nil
        }

        replaceCollections(
            servers: Array(serverMap.values).sorted { $0.name < $1.name },
            workspaces: Array(workspaceMap.values).sorted { $0.order < $1.order }
        )
    }

    func repairOrphanedServers(at date: Date) -> (workspace: Workspace?, servers: [Server]) {
        let originalWorkspaceIDs = Set(workspaces.map(\.id))
        let orphanedServers = servers.filter { !originalWorkspaceIDs.contains($0.workspaceId) }
        guard !orphanedServers.isEmpty else { return (nil, []) }

        var updatedWorkspaces = workspaces
        var repairWorkspace: Workspace?
        if updatedWorkspaces.isEmpty {
            let fallbackWorkspace = makeDefaultWorkspace(id: dependencies.makeID())
            repairWorkspace = Self.workspaceForOrphanRepair(
                existingWorkspaces: updatedWorkspaces,
                servers: servers,
                fallbackWorkspace: fallbackWorkspace
            )
            if let repairWorkspace {
                updatedWorkspaces = [repairWorkspace]
            }
        }

        guard let destination = updatedWorkspaces.first else { return (nil, []) }
        var repairedServers: [Server] = []
        let updatedServers = servers.map { server -> Server in
            guard !originalWorkspaceIDs.contains(server.workspaceId) else { return server }
            var repaired = server
            repaired.workspaceId = destination.id
            repaired.updatedAt = date
            repairedServers.append(repaired)
            return repaired
        }
        replaceCollections(servers: updatedServers, workspaces: updatedWorkspaces)
        return (repairWorkspace, repairedServers)
    }

    func updateLastConnected(for serverID: UUID, at date: Date) throws {
        try requireNoPendingServerDataMutation()
        guard let index = servers.firstIndex(where: { $0.id == serverID }) else { return }
        updateSnapshot { $0.servers[index].lastConnected = date }
        persistCurrentCollections()
    }

    func planWorkspaceReorder(
        from source: IndexSet,
        to destination: Int,
        at date: Date
    ) throws -> [Workspace] {
        try requireNoPendingServerDataMutation()
        var reordered = workspaces
        reordered.moveElements(fromOffsets: source, toOffset: destination)
        for index in reordered.indices {
            var workspace = reordered[index]
            workspace.order = index
            workspace.updatedAt = date
            reordered[index] = workspace
        }
        return reordered
    }

    func refreshFreePlanGeneration(persistCurrentIfNeeded: Bool) {
        if let storedGeneration = dependencies.preferences.freePlanGeneration {
            updateSnapshot { $0.freePlanGeneration = storedGeneration }
            return
        }

        if servers.contains(where: { $0.createdAt < FreeTierLimits.currentOneServerPlanCutoff }) {
            persistFreePlanGeneration(.legacyThreeServers)
        } else if persistCurrentIfNeeded {
            persistFreePlanGeneration(.currentOneServer)
        } else {
            updateSnapshot { $0.freePlanGeneration = .currentOneServer }
        }
    }

    func initialWorkspaceAfterAuthoritativeEmptyRemoteState(
        _ changes: ServerRemoteChanges
    ) -> Workspace? {
        guard initialWorkspaceBootstrapState == .awaitingAuthoritativeRemoteState,
              changes.isFullFetch,
              changes.workspaces.isEmpty,
              changes.servers.isEmpty,
              workspaces.isEmpty,
              servers.isEmpty else {
            return nil
        }
        return makeDefaultWorkspace(id: InitialWorkspaceBootstrapState.workspaceID)
    }

    func completeInitialWorkspaceBootstrap(after changes: ServerRemoteChanges) {
        guard changes.isFullFetch,
              initialWorkspaceBootstrapState == .awaitingAuthoritativeRemoteState else {
            return
        }
        resolveInitialWorkspaceBootstrap()
    }

    func createInitialWorkspaceForLocalUseIfNeeded() {
        guard initialWorkspaceBootstrapState == .awaitingAuthoritativeRemoteState else {
            return
        }
        guard !hasPendingServerDataMutation else { return }
        guard !localCacheContainsUserData else {
            resolveInitialWorkspaceBootstrap()
            return
        }
        let workspace = makeDefaultWorkspace(id: InitialWorkspaceBootstrapState.workspaceID)
        do {
            try dependencies.localRepository.persist(
                servers: servers,
                workspaces: [workspace]
            )
            replaceCollections(servers: servers, workspaces: [workspace])
            resolveInitialWorkspaceBootstrap()
        } catch {
            logger.error("Failed to persist the initial workspace: \(error.localizedDescription)")
        }
    }

    func servers(in workspace: Workspace, environment: ServerEnvironment?) -> [Server] {
        let workspaceServers = servers.filter { $0.workspaceId == workspace.id }
        guard let environment else { return workspaceServers }
        return workspaceServers.filter { $0.environment.id == environment.id }
    }

    func recentServers(limit: Int = 5) -> [Server] {
        servers
            .filter { $0.lastConnected != nil }
            .sorted { ($0.lastConnected ?? .distantPast) > ($1.lastConnected ?? .distantPast) }
            .prefix(max(0, limit))
            .map { $0 }
    }

    func favoriteServers() -> [Server] {
        servers.filter(\.isFavorite)
    }

    func searchServers(_ query: String) -> [Server] {
        guard !query.isEmpty else { return servers }
        let lowercased = query.lowercased()
        return servers.filter {
            $0.name.lowercased().contains(lowercased)
                || $0.host.lowercased().contains(lowercased)
                || $0.username.lowercased().contains(lowercased)
                || $0.tags.contains { $0.lowercased().contains(lowercased) }
        }
    }

    func workspace(withID id: UUID?) -> Workspace? {
        guard let id else { return nil }
        return workspaces.first { $0.id == id }
    }

    func server(withID id: UUID) -> Server? {
        servers.first { $0.id == id }
    }

    func assignmentWorkspaces(for server: Server?, hasProAccess: Bool) -> [Workspace] {
        movePolicy(hasProAccess: hasProAccess).assignmentWorkspaces(for: server)
    }

    func moveDestinations(for server: Server, hasProAccess: Bool) -> [Workspace] {
        movePolicy(hasProAccess: hasProAccess).moveDestinations(for: server)
    }

    func resolvedEnvironment(
        for server: Server,
        destination: Workspace,
        preferredEnvironment: ServerEnvironment? = nil
    ) -> ServerEnvironment {
        ServerMoveSupport.resolveEnvironment(
            currentEnvironment: server.environment,
            preferredEnvironment: preferredEnvironment,
            destination: destination
        )
    }

    func moveRequiresEnvironmentFallback(_ server: Server, destination: Workspace) -> Bool {
        ServerMoveSupport.requiresEnvironmentFallback(
            currentEnvironment: server.environment,
            destination: destination
        )
    }

    func moveRestriction(
        for server: Server,
        destination: Workspace,
        hasProAccess: Bool
    ) -> ServerMoveRestriction? {
        guard server.workspaceId != destination.id else { return nil }
        return movePolicy(hasProAccess: hasProAccess).restriction(
            for: server,
            destination: destination
        )
    }

    func canAssignServer(
        _ server: Server,
        to destination: Workspace,
        hasProAccess: Bool
    ) -> Bool {
        movePolicy(hasProAccess: hasProAccess).canAssign(server, to: destination)
    }

    func canAddServer(hasProAccess: Bool) -> Bool {
        freeTierPolicy.canAddServer(serverCount: servers.count, hasProAccess: hasProAccess)
    }

    func canAddWorkspace(hasProAccess: Bool) -> Bool {
        freeTierPolicy.canAddWorkspace(workspaceCount: workspaces.count, hasProAccess: hasProAccess)
    }

    func makeWorkspaceSaveCandidate(
        editing workspace: Workspace?,
        name: String,
        colorHex: String
    ) -> Workspace {
        let date = dependencies.now()
        return Workspace(
            id: workspace?.id ?? dependencies.makeID(),
            name: name,
            colorHex: colorHex,
            icon: workspace?.icon,
            order: workspace?.order ?? workspaces.count,
            environments: workspace?.environments ?? ServerEnvironment.builtInEnvironments,
            lastSelectedEnvironmentId: workspace?.lastSelectedEnvironmentId,
            lastSelectedServerId: workspace?.lastSelectedServerId,
            createdAt: workspace?.createdAt ?? date,
            updatedAt: date
        )
    }

    var freeServerLimit: Int { freeTierPolicy.serverLimit }
    var isLegacyFreePlan: Bool { freeTierPolicy.isLegacyPlan }

    func unlockedServerIDs(hasProAccess: Bool) -> Set<UUID> {
        freeTierPolicy.unlockedServerIDs(servers: servers, hasProAccess: hasProAccess)
    }

    func unlockedWorkspaceIDs(hasProAccess: Bool) -> Set<UUID> {
        freeTierPolicy.unlockedWorkspaceIDs(workspaces: workspaces, hasProAccess: hasProAccess)
    }

    func isServerLocked(_ server: Server, hasProAccess: Bool) -> Bool {
        !hasProAccess && !unlockedServerIDs(hasProAccess: false).contains(server.id)
    }

    func isWorkspaceLocked(_ workspace: Workspace, hasProAccess: Bool) -> Bool {
        !hasProAccess && !unlockedWorkspaceIDs(hasProAccess: false).contains(workspace.id)
    }

    func lockedServersCount(hasProAccess: Bool) -> Int {
        freeTierPolicy.lockedServerCount(serverCount: servers.count, hasProAccess: hasProAccess)
    }

    func lockedWorkspacesCount(hasProAccess: Bool) -> Int {
        freeTierPolicy.lockedWorkspaceCount(workspaceCount: workspaces.count, hasProAccess: hasProAccess)
    }

    func hasLockedItems(hasProAccess: Bool) -> Bool {
        lockedServersCount(hasProAccess: hasProAccess) > 0
            || lockedWorkspacesCount(hasProAccess: hasProAccess) > 0
    }
}

private extension Array {
    mutating func moveElements(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard !source.isEmpty, source.allSatisfy(indices.contains) else { return }
        let originalCount = count
        let movingElements = source.map { self[$0] }
        for index in source.sorted(by: >) {
            remove(at: index)
        }
        let boundedDestination = Swift.max(0, Swift.min(destination, originalCount))
        let removedBeforeDestination = source.count(in: ..<boundedDestination)
        insert(
            contentsOf: movingElements,
            at: boundedDestination - removedBeforeDestination
        )
    }
}
