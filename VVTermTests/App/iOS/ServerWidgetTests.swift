#if os(iOS)
import AppIntents
import Foundation
import Testing
import WidgetKit
@testable import VVTerm

@MainActor
struct ServerWidgetTests {
    private let server = Server(workspaceId: UUID(), name: "Alpha", host: "host.invalid", username: "private-user")
    private let lifetime = StoreEntitlementSnapshot(accessState: .pro, hasLifetimeAccess: true, subscriptionStatus: nil)

    @Test func onlyExactServerRoutesAreAccepted() throws {
        for destination in ServerWidgetRoute.Destination.allCases {
            let route = ServerWidgetRoute(id: server.id, destination: destination)
            let url = try #require(route.url)
            #expect(ServerWidgetRoute(url: url) == route)
            for suffix in ["?x=1", "#fragment", "/", "/other"] {
                #expect(ServerWidgetRoute(url: try #require(URL(string: url.absoluteString + suffix))) == nil)
            }
        }
        for prefix in ["https://stats/", "vvterm-widget://other/", "vvterm-widget://user@files/"] {
            let url = try #require(URL(string: prefix + server.id.uuidString))
            #expect(ServerWidgetRoute(url: url) == nil)
        }
    }

    @Test func shortcutsReuseTabsAndStatsNeverCreatesATerminal() {
        let id = server.id
        let tab = UUID()
        func request(_ target: ServerWidgetRoute.Destination, _ tab: UUID?) -> SessionListActions.Request? {
            ServerWidgetRoute(id: id, destination: target).request(
                for: server, configuration: .default, terminalID: tab, fileID: tab
            )
        }
        #expect(request(.terminal, tab) == .select(.terminal(serverID: id, tabID: tab)))
        #expect(request(.terminal, nil) == .open(id, .terminal))
        #expect(request(.files, tab) == .select(.files(serverID: id, tabID: tab)))
        #expect(request(.files, nil) == .open(id, .files))
        #expect(request(.stats, nil) == .open(id, .stats))
        #expect(request(.stats, tab) == .open(id, .stats))
        var rex = server
        rex.connectionMode = .rex
        let stats = ServerWidgetRoute(id: id, destination: .stats)
        #expect(stats.request(for: rex, configuration: .default, terminalID: nil, fileID: nil) == nil)
    }

    @Test func privacyModeShowsOnlyTheSavedNameInThePicker() {
        guard #available(iOS 17, *) else { return }
        let visibility = WidgetServer.Visibility(appLocked: false, privacyMode: true)
        let choice = WidgetServer(server: server, workspace: "Production", visibility: visibility)
        let display = choice.displayRepresentation
        #expect(String(localized: display.title) == server.name)
        #expect(display.subtitle == nil)
        #expect(choice.context == nil)
        #expect(choice.automaticChecks)
    }

    @Test func privacyAllowsStatsButLocksStillProtectServerData() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let cache = ServerWidgetCache(file: file, reload: { _ in })
        var snapshot = ServerManagerSnapshot(servers: [server], freePlanGeneration: .currentOneServer)
        let sample = WidgetReading(date: Date(), cpu: 20, memory: 40, uptime: 120)
        await cache.update(snapshot, visibility: .nameOnly, entitlement: lifetime)
        #expect(await cache.due([server.id], now: Date()) == [server.id])
        await cache.record([server.id: sample])
        let data = ServerWidgetData.read(from: file)
        #expect(data.servers.first?.label == server.name)
        #expect(data.servers.first?.context == nil)
        #expect(data.readings[server.id] == [sample])
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains(server.host) && !text.contains(server.username))
        for appLocked in [true, false] {
            snapshot.servers[0].requiresBiometricUnlock = !appLocked
            let visibility = WidgetServer.Visibility(appLocked: appLocked, privacyMode: true)
            await cache.update(snapshot, visibility: visibility, entitlement: lifetime)
            await cache.record([server.id: sample])
            let locked = ServerWidgetData.read(from: file)
            #expect(locked.servers.first?.name == nil)
            #expect(locked.readings.isEmpty)
            #expect(await cache.due([server.id], now: Date()).isEmpty)
        }
    }

    @Test func statsForWidgetsIncludeFirstMeasurementAndSlowPolls() async {
        let factory = StatsTestSessionFactory(behaviors: [])
        var samples: [Double] = []
        let collector = ServerStatsCollector(
            dependencies: ServerStatsCollectorDependencies(
                makeOwnedConnection: factory.makeOwnedConnection,
                makeSession: factory.makeSession,
                makeAttemptID: UUID.init
            ),
            onSample: { stats, id in
                #expect(id == server.id)
                samples.append(stats.cpuUsage)
            }
        )
        await collector.startCollecting(for: StatsTestTarget(serverID: server.id))
        defer { collector.stopCollecting() }
        var stats = ServerStats()
        stats.memoryTotal = 100
        stats.memoryUsed = 30
        stats.timestamp = Date().addingTimeInterval(-20)
        stats.cpuUsage = 23
        collector.applyCollectedSnapshot(stats)
        #expect(samples == [23])
        stats.timestamp = Date()
        stats.cpuUsage = 0
        collector.applyCollectedSnapshot(stats)
        #expect(samples == [23, 0])
    }

    @Test func pickerUsesStableIDsAndLimitsEachFamily() {
        guard #available(iOS 17, *) else { return }
        let intent = ServerWidgetIntent()
        let choices = (0..<7).map { _ in
            WidgetServer(id: UUID(), name: "Duplicate", context: nil, supportsSSH: true, automaticChecks: true)
        }
        intent.servers = choices
        #expect(intent.selection(for: .systemSmall) == [choices[0].id])
        #expect(intent.selection(for: .accessoryRectangular) == [choices[0].id])
        #expect(intent.selection(for: .systemLarge) == choices.prefix(3).map(\.id))
        #expect(intent.selection(for: .systemExtraLarge) == choices.prefix(6).map(\.id))
        intent.servers = [choices[0], choices[0]]
        #expect(intent.selection(for: .systemLarge) == [choices[0].id])
    }

    @Test func proExpiryGraceAndLifetime() {
        let now = Date()
        let expiry = now.addingTimeInterval(120)
        func resolve(_ state: StoreSubscriptionState, _ access: StoreAccessState) -> WidgetStatsAccess {
            let status = StoreSubscriptionStatus(
                transaction: .verified(.init(productID: "test", expirationDate: expiry)), state: state
            )
            return .resolve(.init(accessState: access, hasLifetimeAccess: false, subscriptionStatus: status), now: now)
        }
        #expect(!WidgetStatsAccess.resolve(.checking, now: now).allowsStats(at: now))
        #expect(WidgetStatsAccess.resolve(.free, now: now) == .free)
        #expect(WidgetStatsAccess.resolve(lifetime, now: now).allowsStats(at: expiry))
        #expect(resolve(.subscribed, .pro).allowsStats(at: now))
        #expect(!resolve(.subscribed, .pro).allowsStats(at: expiry))
        #expect(resolve(.expired, .free) == .expired)
        #expect(resolve(.inGracePeriod, .pro).allowsStats(at: expiry))
        #expect(resolve(.inBillingRetryPeriod, .pro).allowsStats(at: expiry))
    }

    @Test func linuxSampleUsesOneIntervalAndRejectsMissingData() throws {
        let output = """
        cpu 100 0 100 800 0 0 0 0
        cpu 110 0 110 880 0 0 0 0
        1000.00 5.00
        MemTotal: 1024 kB
        MemAvailable: 256 kB
        """
        var stats = try #require(LinuxStatsCollector().widgetSample(output))
        let reading = try #require(WidgetReading(stats: stats, now: Date()))
        #expect(reading.cpu == 20)
        #expect(reading.memory == 75)
        #expect(reading.uptime == 1000)
        #expect(LinuxStatsCollector().widgetSample("partial") == nil)
        stats.cpuUsage = .nan
        #expect(WidgetReading(stats: stats, now: Date()) == nil)
        stats.cpuUsage = 10
        stats.memoryTotal = 0
        #expect(WidgetReading(stats: stats, now: Date()) == nil)
    }

    @Test func metricPickerAllowsIndependentCombinationsAndLimitsEachSize() async throws {
        guard #available(iOS 17, *) else { return }
        let intent = ServerWidgetIntent()
        #expect(ShortcutWidgetIntent().monitorMetrics(for: .systemLarge).isEmpty)
        #expect(intent.monitorMetrics(for: .systemSmall) == [.cpu, .memory])
        #expect(intent.monitorMetrics(for: .accessoryCircular) == [.cpu])
        let query = WidgetMetric.defaultQuery
        let options = try await query.suggestedEntities()
        #expect(options == [.cpu, .memory, .gpu, .storage, .network, .status, .uptime])
        intent.metrics = try await query.entities(for: ["gpu", "gpu", "storage", "unknown", "memory", "cpu", "status", "uptime", "network"])
        for (family, limit) in [(WidgetFamily.accessoryCircular, 1), (.accessoryInline, 1),
                                (.accessoryRectangular, 2), (.systemSmall, 2), (.systemMedium, 3),
                                (.systemLarge, 4), (.systemExtraLarge, 4)] {
            let expected: [WidgetMetric] = [.gpu, .storage, .memory, .cpu]
            #expect(intent.monitorMetrics(for: family) == Array(expected.prefix(limit)))
        }
        for first in options {
            intent.metrics = [first]
            #expect(intent.monitorMetrics(for: .systemSmall) == [first])
            for second in options where second != first {
                intent.metrics = [first, second]
                #expect(intent.monitorMetrics(for: .systemSmall) == [first, second])
            }
        }
        intent.metrics = []
        #expect(intent.monitorMetrics(for: .systemSmall) == [.cpu, .memory])
    }

    @Test func monitorMetricsUseTheSystemDriveAndBusiestReportedGPU() throws {
        guard #available(iOS 17, *) else { return }
        let monitor = ServerWidgetIntent()
        monitor.metrics = [.storage, .gpu]
        var stats = ServerStats()
        stats.memoryTotal = 400
        stats.memoryUsed = 100
        stats.cpuUsage = 17
        let initial = try #require(WidgetReading(stats: stats, now: Date()))
        #expect(WidgetMetric.cpu.value(in: initial) == 17)
        #expect(WidgetMetric.memory.value(in: initial) == 25)
        #expect(WidgetMetric.gpu.value(in: initial) == nil)
        #expect(WidgetMetric.storage.value(in: initial) == nil)
        stats.gpuSamples = LinuxStatsCollector().parseNvidiaSamples(
            "0,30,10,100,50,40\n1,72,20,100,55,45\n2,101,0,100,0,0", timestamp: Date()
        )
        for drive in ["/", "C:\\"] {
            stats.volumes = [VolumeInfo(mountPoint: "/mnt", used: 90, total: 100),
                             VolumeInfo(mountPoint: drive, used: 60, total: 100)]
            let reading = try #require(WidgetReading(stats: stats, now: Date()))
            let values = monitor.monitorMetrics(for: .systemSmall).compactMap { $0.value(in: reading) }
            #expect(values == [60, 72])
        }
    }

    @Test func onlyNoninteractiveSSHServersCanRefresh() {
        var target = server
        #expect(target.allowsWidgetChecks)
        for mode in [SSHConnectionMode.tailscale, .rex, .cloudflare] {
            target.connectionMode = mode
            #expect(!target.allowsWidgetChecks)
        }
        target.cloudflareAccessMode = .serviceToken
        #expect(target.allowsWidgetChecks)
        target.requiresBiometricUnlock = true
        #expect(!target.allowsWidgetChecks)
    }

    @Test func liveStatsCoalesceFrequentSamplesAndKeepTheLatestReading() async {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let cache = ServerWidgetCache(file: file, reload: { _ in })
        let snapshot = ServerManagerSnapshot(servers: [server], freePlanGeneration: .currentOneServer)
        await cache.update(snapshot, visibility: .nameOnly, entitlement: lifetime)
        let now = Date()
        for offset in [10, 8, 6, 4, 2, 0] {
            let sample = WidgetReading(date: now.addingTimeInterval(-Double(offset)), cpu: Double(offset),
                                       memory: 40, uptime: nil)
            await cache.record([server.id: sample])
        }
        #expect(ServerWidgetData.read(from: file).readings[server.id]?.map(\.cpu) == [10, 0])
    }

    @Test func historyIsBoundedAndDoesNotRedateOldSamples() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "history")
        let cache = ServerWidgetCache(file: file, reload: { _ in })
        let snapshot = ServerManagerSnapshot(servers: [server], freePlanGeneration: .currentOneServer)
        await cache.update(snapshot, visibility: .details, entitlement: lifetime)
        let date = Date()
        for i in (0...20).reversed() {
            let sample = WidgetReading(date: date.addingTimeInterval(-Double(i) * 900), cpu: 10, memory: 80, uptime: nil)
            await cache.record([server.id: sample])
        }
        let history = ServerWidgetData.read(from: file).readings[server.id]
        #expect(history?.count == ServerWidgetData.historyLimit)
        #expect(history?.last?.date == date)
        await cache.update(snapshot, visibility: .locked, entitlement: lifetime)
        #expect(ServerWidgetData.read(from: file).readings.isEmpty)
    }

    @Test func cacheRespectsPrivacyDeletionAndFreshness() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "data")
        let cache = ServerWidgetCache(file: file, reload: { _ in })
        var snapshot = ServerManagerSnapshot(servers: [server], freePlanGeneration: .currentOneServer)
        await cache.update(snapshot, visibility: .details, entitlement: .free)
        let id = server.id
        let now = Date()
        let sample = WidgetReading(date: now, cpu: 10, memory: 30, uptime: nil)
        await cache.record([id: sample])
        #expect(ServerWidgetData.read(from: file).readings.isEmpty)
        await cache.update(snapshot, visibility: .details, entitlement: lifetime)
        await cache.record([id: sample])
        #expect(ServerWidgetData.read(from: file).readings[id]?.last == sample)
        #expect(await cache.due([id], now: now.addingTimeInterval(59), interval: 60).isEmpty)
        #expect(await cache.due([id], now: now.addingTimeInterval(60), interval: 60) == [id])
        #expect(await cache.due([id], now: now.addingTimeInterval(1799)).isEmpty)
        #expect(await cache.due([id], now: now.addingTimeInterval(1800)) == [id])
        #expect(await cache.due([], now: now.addingTimeInterval(1800)).isEmpty)
        snapshot.servers[0].name = "Renamed"
        await cache.update(snapshot, visibility: .details, entitlement: lifetime)
        #expect(ServerWidgetData.read(from: file).servers.first?.name == "Renamed")
        #expect(ServerWidgetData.read(from: file).readings[id]?.last == sample)
        for offset in 1...15 {
            let older = WidgetReading(date: now.addingTimeInterval(-Double(offset)), cpu: 5, memory: 40, uptime: nil)
            await cache.record([id: older])
        }
        #expect(ServerWidgetData.read(from: file).readings[id] == [sample])
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains(server.host) && !text.contains(server.username))
        snapshot.servers[0].requiresBiometricUnlock = true
        await cache.update(snapshot, visibility: .details, entitlement: lifetime)
        #expect(ServerWidgetData.read(from: file).readings.isEmpty)
        #expect(ServerWidgetData.read(from: file).servers.first?.name == nil)
        #expect(await cache.due([id], now: now).isEmpty)
        snapshot.servers.removeAll()
        await cache.update(snapshot, visibility: .details, entitlement: lifetime)
        #expect(ServerWidgetData.read(from: file).servers.isEmpty)
        try Data("invalid".utf8).write(to: file)
        #expect(ServerWidgetData.read(from: file) == ServerWidgetData())
    }
}
#endif
