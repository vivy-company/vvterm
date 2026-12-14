#if os(iOS)
import Combine
import Foundation
import WidgetKit

nonisolated extension WidgetStatsAccess {
    static func resolve(_ entitlement: StoreEntitlementSnapshot, now: Date) -> Self {
        switch entitlement.accessState {
        case .checking: return .verify
        case .free:
            if let status = entitlement.subscriptionStatus, status.state == .expired,
               case .verified = status.transaction { return .expired }
            return .free
        case .pro:
            if entitlement.hasLifetimeAccess { return .lifetime }
            if let status = entitlement.subscriptionStatus, status.state == .subscribed,
               let expiry = status.expirationDate, expiry > now {
                return .subscription(until: expiry)
            }
            // Recheck verified grace, billing retry and purchases without an end date.
            return .subscription(until: now.addingTimeInterval(24 * 3600))
        }
    }
}

nonisolated extension Server {
    var allowsWidgetChecks: Bool {
        !requiresBiometricUnlock && connectionMode.usesSSHCredentials &&
            (connectionMode != .cloudflare || cloudflareAccessMode == .serviceToken)
    }
}

nonisolated extension WidgetServer {
    enum Visibility: Sendable {
        case details, nameOnly, locked

        init(appLocked: Bool, privacyMode: Bool) {
            self = appLocked ? .locked : (privacyMode ? .nameOnly : .details)
        }
    }

    init(server: Server, workspace: String?, visibility: Visibility) {
        let hidden = visibility == .locked || server.requiresBiometricUnlock
        let context = [workspace, server.environment.name].compactMap { $0 }.joined(separator: " · ")
        self.init(
            id: server.id,
            name: hidden ? nil : String(server.name.unicodeScalars.prefix(96)),
            context: !hidden && visibility == .details ? String(context.unicodeScalars.prefix(96)) : nil,
            supportsSSH: server.connectionMode.supportsSSHServices,
            automaticChecks: !hidden && server.allowsWidgetChecks
        )
    }
}

nonisolated extension WidgetReading {
    init?(stats: ServerStats, now: Date) {
        guard stats.memoryTotal > 0, stats.memoryUsed <= stats.memoryTotal else { return nil }
        self.init(date: stats.timestamp, cpu: stats.cpuUsage, memory: stats.memoryPercent,
                  uptime: stats.uptime.isFinite && stats.uptime > 0 ? stats.uptime : nil, memoryCapacity: stats.memoryTotal)
        gpu = stats.gpuSamples.compactMap(\.utilizationPercent).filter { (0...100).contains($0) }.max()
        storage = stats.volumes.first {
            ($0.mountPoint == "/" || $0.mountPoint == "C:\\") && $0.total > 0 && $0.used <= $0.total
        }?.percent
        if stats.networkRxTotal > 0 || stats.networkTxTotal > 0 || stats.networkRxSpeed > 0 || stats.networkTxSpeed > 0 {
            network = Network(download: stats.networkRxSpeed, upload: stats.networkTxSpeed)
        }
        guard isValid(at: now) else { return nil }
    }
}

actor ServerWidgetCache {
    private let file: URL?
    private let reload: @Sendable (String) -> Void
    private var saved: ServerWidgetData?

    init(file: URL? = ServerWidgetData.file, reload: @escaping @Sendable (String) -> Void = {
        WidgetCenter.shared.reloadTimelines(ofKind: $0)
    }) {
        self.file = file
        self.reload = reload
    }

    func update(_ snapshot: ServerManagerSnapshot, visibility: WidgetServer.Visibility, entitlement: StoreEntitlementSnapshot) {
        let previous = saved ?? ServerWidgetData.read(from: file)
        var data = previous
        let workspaces = Dictionary(snapshot.workspaces.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        data.servers = snapshot.servers.prefix(ServerWidgetData.maximumServers).map {
            WidgetServer(server: $0, workspace: workspaces[$0.workspaceId], visibility: visibility)
        }
        let now = Date()
        if entitlement.accessState != .checking {
            data.access = .resolve(entitlement, now: now)
        }
        let eligible = Set(data.servers.filter { $0.name != nil && $0.supportsSSH }.map(\.id))
        data.failedChecks = previous.failedChecks?.filter { eligible.contains($0.key) && $0.value <= now }
        data.readings = previous.readings.filter { eligible.contains($0.key) && $0.value.allSatisfy { $0.isValid(at: now) } }
        persist(data, previous: previous)
    }

    func record(_ readings: [UUID: WidgetReading], failures: [UUID: Date] = [:]) {
        let now = Date()
        guard let previous = saved, previous.access.allowsStats(at: now) else { return }
        // Rate limit only successful writes. Retry a rejected first sample on the next poll.
        let fresh = readings.filter { id, sample in
            let last = previous.lastCheck(id)
            let ready = previous.failedChecks?[id] != nil ? sample.date > last : sample.date.timeIntervalSince(last) >= 10
            return sample.isValid(at: now) && ready &&
                previous.servers.contains { $0.id == id && $0.name != nil && $0.supportsSSH }
        }
        guard !fresh.isEmpty || !failures.isEmpty else { return }
        var data = previous
        for (id, date) in failures where date > previous.lastCheck(id) && date <= now {
            guard previous.servers.contains(where: { $0.id == id && $0.automaticChecks }) else { continue }
            if data.failedChecks == nil { data.failedChecks = [:] }
            data.failedChecks?[id] = date
        }
        for (id, sample) in fresh {
            data.failedChecks?[id] = nil
            let recent = (previous.readings[id] ?? []).suffix(ServerWidgetData.historyLimit - 1)
            data.readings[id] = recent.filter { sample.date.timeIntervalSince($0.date) < 6 * 3600 } + [sample]
        }
        // Keep the shared file small even when the server list is very large.
        if data.readings.count > ServerWidgetData.maximumHistories {
            let latest = data.readings.sorted {
                ($0.value.last?.date ?? .distantPast) > ($1.value.last?.date ?? .distantPast)
            }
            for old in latest.dropFirst(ServerWidgetData.maximumHistories) { data.readings[old.key] = nil }
        }
        persist(data, previous: previous)
    }

    func due(_ ids: Set<UUID>, now: Date, interval: TimeInterval = ServerWidgetData.interval) -> [UUID] {
        guard let saved, saved.access.allowsStats(at: now) else { return [] }
        return saved.servers.filter {
            ids.contains($0.id) && $0.automaticChecks &&
                now.timeIntervalSince(saved.lastCheck($0.id)) >= interval
        }.sorted {
            saved.lastCheck($0.id) < saved.lastCheck($1.id)
        }.map(\.id)
    }

    private func persist(_ data: ServerWidgetData, previous: ServerWidgetData) {
        guard let file else { return }
        saved = previous
        guard previous != data else { return }
        do {
            try data.save(to: file)
            saved = data
        } catch {
            // Never keep an obsolete list after a privacy change or a deletion.
            try? FileManager.default.removeItem(at: file)
            saved = nil
        }
        if previous.servers != data.servers || saved == nil { reload(VVTermWidgetKind.shortcuts) }
        reload(VVTermWidgetKind.stats)
    }
}

@MainActor
final class ServerWidgetSync {
    let cache = ServerWidgetCache()
    private let store: StoreManager
    private var subscription: AnyCancellable?
    @Published var privacyMode: Bool

    init(servers: ServerManager, store: StoreManager, lock: AppLockManager, privacyMode: Bool) {
        self.privacyMode = privacyMode
        self.store = store
        guard #available(iOS 17, *) else { return }
        subscription = Publishers.CombineLatest4(
            servers.stateStore.$snapshot, store.$entitlementSnapshot.removeDuplicates(),
            lock.$fullAppLockEnabled.removeDuplicates(), $privacyMode.removeDuplicates()
        ).sink { [cache] snapshot, entitlement, locked, privacy in
            let visibility = WidgetServer.Visibility(appLocked: locked, privacyMode: privacy)
            Task { await cache.update(snapshot, visibility: visibility, entitlement: entitlement) }
        }
    }

    func publish(_ stats: ServerStats, for id: UUID) {
        guard subscription != nil, store.isPro,
              let reading = WidgetReading(stats: stats, now: Date()) else { return }
        Task { await cache.record([id: reading]) }
    }
}
#endif
