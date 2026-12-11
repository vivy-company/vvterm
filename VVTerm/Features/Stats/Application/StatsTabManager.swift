import Combine
import Foundation

@MainActor
final class StatsTabManager: ObservableObject {
    @Published private(set) var tabsByServer: [UUID: StatsTab] = [:] {
        didSet { persistSnapshotIfNeeded() }
    }

    private let defaults: UserDefaults
    private let persistenceKey = "statsTabsSnapshot.v1"
    private var isRestoring = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        restoreSnapshot()
    }

    var serverIdsWithOpenTabs: Set<UUID> {
        Set(tabsByServer.keys)
    }

    func tab(for serverId: UUID) -> StatsTab? {
        tabsByServer[serverId]
    }

    func hasOpenTab(for serverId: UUID) -> Bool {
        tabsByServer[serverId] != nil
    }

    @discardableResult
    func openTab(for serverId: UUID) -> StatsTab {
        if let existing = tabsByServer[serverId] {
            return existing
        }

        let tab = StatsTab(serverId: serverId)
        tabsByServer[serverId] = tab
        return tab
    }

    @discardableResult
    func closeTab(for serverId: UUID) -> StatsTab? {
        tabsByServer.removeValue(forKey: serverId)
    }

    func disconnect(serverId: UUID) {
        tabsByServer.removeValue(forKey: serverId)
    }

    private func persistSnapshotIfNeeded() {
        guard !isRestoring else { return }
        let snapshot = StatsTabSnapshot(
            tabsByServer: Dictionary(
                uniqueKeysWithValues: tabsByServer.map { serverId, tab in
                    (serverId.uuidString, tab)
                }
            )
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: persistenceKey)
    }

    private func restoreSnapshot() {
        guard let data = defaults.data(forKey: persistenceKey),
              let snapshot = try? JSONDecoder().decode(StatsTabSnapshot.self, from: data),
              snapshot.schemaVersion == StatsTabSnapshot.currentSchemaVersion else {
            tabsByServer = [:]
            return
        }

        isRestoring = true
        var restored: [UUID: StatsTab] = [:]
        for (serverIdString, tab) in snapshot.tabsByServer {
            guard let serverId = UUID(uuidString: serverIdString),
                  tab.serverId == serverId else { continue }
            restored[serverId] = tab
        }
        tabsByServer = restored
        isRestoring = false
    }
}
