#if os(iOS)
import Foundation
import Testing
@testable import VVTerm

@MainActor
struct WidgetMonitoringTests {
    @Test func linuxNetworkSharesTheCPUSamplingWindow() throws {
        let output = """
        eth0: 100 1 0 0 0 0 0 0 200 1 0 0 0 0 0 0
        lo: 800 0 0 0 0 0 0 0 900 0 0 0 0 0 0 0
        ---NET---
        cpu 100 0 100 800 0 0 0 0
        cpu 110 0 110 880 0 0 0 0
        3800.00 5.00
        MemTotal: 1024 kB
        MemAvailable: 256 kB
        ---NET---
        eth0: 2148 1 0 0 0 0 0 0 712 1 0 0 0 0 0 0
        """
        let stats = try #require(LinuxStatsCollector().widgetSample(output))
        let sample = try #require(WidgetReading(stats: stats, now: Date()))
        #expect(sample.network == .init(download: 2048, upload: 512))
        #expect(sample.uptime == 3800)
        #expect(sample.cpu == 20)
        #expect(!LinuxStatsCollector.widgetCommand(network: false).contains("/proc/net/dev"))
        #expect(LinuxStatsCollector.widgetCommand(network: true).contains("/proc/net/dev"))
    }

    @Test func ratesHandleIdleTrafficResetAndOverflow() throws {
        var stats = ServerStats()
        stats.memoryTotal = 100
        stats.applyWidgetNetwork(from: (40, 30), to: (2, 80))
        #expect(WidgetReading(stats: stats, now: Date())?.network == nil)
        stats.applyWidgetNetwork(from: (1, 1), to: (.max, .max), seconds: 0.01)
        #expect(WidgetReading(stats: stats, now: Date())?.network == nil)
        stats.applyWidgetNetwork(from: (40, 30), to: (40, 30))
        #expect(WidgetReading(stats: stats, now: Date())?.network == .init(download: 0, upload: 0))
        stats.applyWidgetNetwork(from: (40, 30), to: (100, 80), seconds: 2)
        #expect(WidgetReading(stats: stats, now: Date())?.network == .init(download: 30, upload: 25))
    }

    @Test func failedChecksPreserveReadingsAndClearAfterRecoveryOrLock() async {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let cache = ServerWidgetCache(file: file, reload: { _ in })
        let server = Server(workspaceId: UUID(), name: "Test", host: "host.invalid", username: "test")
        let snapshot = ServerManagerSnapshot(servers: [server], freePlanGeneration: .currentOneServer)
        let pro = StoreEntitlementSnapshot(accessState: .pro, hasLifetimeAccess: true, subscriptionStatus: nil)
        let id = server.id
        let now = Date()
        let failure = now.addingTimeInterval(-2)
        let old = WidgetReading(date: now.addingTimeInterval(-5), cpu: 3, memory: 30, uptime: 180)
        let fresh = WidgetReading(date: now.addingTimeInterval(-1), cpu: 1, memory: 20, uptime: 184)
        await cache.update(snapshot, visibility: .nameOnly, entitlement: pro)
        await cache.record([id: old])
        await cache.record([:], failures: [id: failure])
        let failed = ServerWidgetData.read(from: file)
        #expect(failed.readings[id] == [old])
        #expect(WidgetCheck(reading: old, failure: failed.failedChecks?[id], at: now) == .failed)
        #expect(WidgetCheck(reading: nil, failure: failure, at: now) == .failed)
        #expect(WidgetCheck(reading: nil, failure: nil, at: now) == .unknown)
        #expect(await cache.due([id], now: now, interval: 60).isEmpty)
        await cache.record([id: fresh])
        await cache.record([:], failures: [id: failure])
        let recovered = ServerWidgetData.read(from: file)
        #expect(recovered.failedChecks?[id] == nil)
        #expect(recovered.readings[id]?.last == fresh)
        #expect(WidgetCheck(reading: fresh, failure: nil, at: now) == .online)
        #expect(WidgetCheck(reading: fresh, failure: nil, at: now.addingTimeInterval(1800)) == .unknown)
        await cache.record([:], failures: [id: now])
        await cache.update(snapshot, visibility: .locked, entitlement: pro)
        #expect(ServerWidgetData.read(from: file).failedChecks?[id] == nil)
    }
}
#endif
