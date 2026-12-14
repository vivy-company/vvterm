#if os(iOS)
import Combine
import Foundation
import WidgetKit

@MainActor
final class ServerWidgetRefresh {
    private var refreshing = false
    let sync: ServerWidgetSync
    let servers: ServerManager
    let lock: AppLockManager
    let store: StoreManager
    let probe: WidgetStatsProbe

    init(servers: ServerManager, lock: AppLockManager, store: StoreManager, defaults: UserDefaults, probe: WidgetStatsProbe) {
        self.servers = servers
        self.lock = lock
        self.store = store
        self.probe = probe
        sync = ServerWidgetSync(servers: servers, store: store, lock: lock,
                                privacyMode: defaults.bool(forKey: PrivacyModeSettings.enabledKey))
    }

    func monitor(using runtime: ServerStatsRuntimeStore) async {
        guard #available(iOS 17, *), store.isPro, !lock.fullAppLockEnabled else { return }
        // Let a widget tap mount its dashboard before considering a separate connection.
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        let selected = await selectedServers()
        guard !selected.isEmpty else { return }
        let interval: TimeInterval = 60
        while !Task.isCancelled, store.isPro, !lock.fullAppLockEnabled {
            await refresh(selected, interval: interval, runtime: runtime)
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
        }
    }

    func run(using runtime: ServerStatsRuntimeStore) async {
        guard #available(iOS 17, *), !lock.fullAppLockEnabled else { return }
        let selected = await selectedServers()
        guard !selected.isEmpty, !Task.isCancelled else { return }
        if store.accessState == .checking {
            // On a background launch the Store already has a verification in progress.
            for await state in store.$entitlementSnapshot.values where state.accessState != .checking { break }
        } else {
            await store.checkEntitlements()
        }
        await refresh(selected, interval: ServerWidgetData.interval, runtime: runtime)
    }

    private func refresh(_ selected: [UUID: Set<WidgetMetric>], interval: TimeInterval, runtime: ServerStatsRuntimeStore) async {
        guard store.isPro, !Task.isCancelled, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let due = await sync.cache.due(Set(selected.keys), now: Date(), interval: interval)
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        var readings: [UUID: WidgetReading] = [:]
        var failures: [UUID: Date] = [:]
        for id in due {
            guard !Task.isCancelled, ContinuousClock.now < deadline, store.isPro,
                  !lock.fullAppLockEnabled else { break }
            guard !runtime.isCollecting(for: id),
                  let server = servers.stateStore.server(withID: id),
                  server.allowsWidgetChecks else { continue }
            let started = Date()
            let result: ServerStats?
            do {
                result = try await probe.read(server, metrics: selected[id] ?? [], deadline: deadline)
            } catch is CancellationError {
                break
            } catch {
                // A timeout or authentication failure does not prove that the host is offline.
                if !Task.isCancelled { failures[id] = started }
                result = nil
            }
            guard let current = servers.stateStore.server(withID: id),
                  ServerCredentialBinding(server: current) == ServerCredentialBinding(server: server),
                  current.allowsWidgetChecks else {
                failures[id] = nil
                continue
            }
            if let result { readings[id] = WidgetReading(stats: result, now: Date()) }
        }
        guard !Task.isCancelled, store.isPro, !lock.fullAppLockEnabled else { return }
        await sync.cache.record(readings, failures: failures)
    }

    @available(iOS 17, *)
    private func selectedServers() async -> [UUID: Set<WidgetMetric>] {
        let widgets: [WidgetInfo] = await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                continuation.resume(returning: (try? result.get()) ?? [])
            }
        }
        var result: [UUID: Set<WidgetMetric>] = [:]
        for widget in widgets where widget.kind == VVTermWidgetKind.stats {
            guard let intent = widget.widgetConfigurationIntent(of: ServerWidgetIntent.self) else { continue }
            let metrics = intent.monitorMetrics(for: widget.family)
            for id in intent.selection(for: widget.family) {
                result[id, default: []].formUnion(metrics)
            }
        }
        return result
    }
}
#endif
