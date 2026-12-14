#if os(iOS)
import AppIntents
import BackgroundTasks
import SwiftUI
import WidgetKit

@available(iOS 17, *)
private var serverFamilies: [WidgetFamily] {
    var result: [WidgetFamily] = [
        .systemSmall, .systemMedium, .systemLarge, .systemExtraLarge,
        .accessoryInline, .accessoryCircular, .accessoryRectangular
    ]
    #if compiler(>=6.4)
    if #available(iOS 27, *) { result.append(.systemExtraLargePortrait) }
    #endif
    return result
}

@available(iOS 17, *)
struct ServerShortcutsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: VVTermWidgetKind.shortcuts, intent: ShortcutWidgetIntent.self,
                               provider: ServerProvider<ShortcutWidgetIntent>()) { entry in
            ServerWidgetView(entry: entry)
        }
        .configurationDisplayName("Server Shortcuts")
        .description("Open Terminal, Files or Stats for a saved server.")
        .supportedFamilies(serverFamilies)
    }
}

@available(iOS 17, *)
struct ServerStatsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: VVTermWidgetKind.stats, intent: ServerWidgetIntent.self,
                               provider: ServerProvider<ServerWidgetIntent>()) { entry in
            ServerWidgetView(entry: entry)
        }
        .configurationDisplayName("System Monitor")
        .description("See CPU, memory and the last check time with VVTerm Pro.")
        .supportedFamilies(serverFamilies)
    }
}

struct ServerWidgetEntry: TimelineEntry {
    var date: Date
    let metrics: [WidgetMetric]
    let servers: [WidgetServer]
    let access: WidgetStatsAccess
    let readings: [UUID: [WidgetReading]]
    var needsFirstServer = false
    var failedChecks: [UUID: Date] = [:]

    func check(_ server: WidgetServer) -> WidgetCheck {
        guard server.name != nil, access.allowsStats(at: date) else { return .unknown }
        return WidgetCheck(reading: reading(server), failure: failedChecks[server.id], at: date)
    }

    func lastCheck(_ server: WidgetServer) -> Date {
        max(reading(server)?.date ?? .distantPast, failedChecks[server.id] ?? .distantPast)
    }

    var isMonitor: Bool { !metrics.isEmpty }

    var needsPro: Bool {
        isMonitor && (access == .free || access == .expired)
    }

    func reading(_ server: WidgetServer) -> WidgetReading? {
        guard isMonitor, server.name != nil, access.allowsStats(at: date),
              let value = readings[server.id]?.last, value.isValid(at: date) else { return nil }
        return value
    }
}

@available(iOS 17, *)
private struct ServerProvider<Configuration: WidgetConfigurationIntent & ServerPickingIntent>: AppIntentTimelineProvider {

    func placeholder(in context: Context) -> ServerWidgetEntry {
        sample(metrics: Configuration().monitorMetrics(for: context.family), family: context.family)
    }

    private func sample(metrics: [WidgetMetric], family: WidgetFamily) -> ServerWidgetEntry {
        let now = Date()
        let count: Int
        switch family {
        case .systemSmall, .systemMedium, .accessoryInline, .accessoryCircular, .accessoryRectangular: count = 1
        case .systemLarge: count = 3
        default: count = 6
        }
        let examples = [("VVTerm", "Production"), ("Atlas", "Staging"), ("Nova", "Development"),
                        ("Aurora", "Production"), ("Vega", "Staging"), ("Lyra", "Development")]
        let servers = examples.prefix(count).map {
            WidgetServer(id: UUID(), name: $0.0, context: $0.1, supportsSSH: true, automaticChecks: false)
        }
        var readings: [UUID: [WidgetReading]] = [:]
        let values = [18, 37, 25, 49, 57, 28, 51, 84, 43, 24, 56, 32]
        for (index, server) in servers.enumerated() where !metrics.isEmpty {
            readings[server.id] = values.indices.map { i in
                let date = now.addingTimeInterval(Double(i - values.count + 1) * ServerWidgetData.interval - Double(120 + 60 * index))
                return WidgetReading(date: date, cpu: Double(values[(i + index) % values.count]),
                                     memory: Double(38 + values[(i + index + 3) % values.count] / 2),
                                     uptime: 186000, memoryCapacity: 8_589_934_592,
                                     gpu: Double(values[i]), storage: 64,
                                     network: .init(download: UInt64(values[i]) * 124_000, upload: UInt64(values[i]) * 7200))
            }
        }
        return ServerWidgetEntry(date: now, metrics: metrics, servers: servers, access: .lifetime, readings: readings)
    }

    func snapshot(for configuration: Configuration, in context: Context) async -> ServerWidgetEntry {
        let metrics = configuration.monitorMetrics(for: context.family)
        if context.isPreview { return sample(metrics: metrics, family: context.family) }
        let data = ServerWidgetData.read()
        let ids = configuration.selection(for: context.family)
        let servers = ids.compactMap { id in data.servers.first { $0.id == id } }
        let now = Date()
        let readings = !metrics.isEmpty && data.access.allowsStats(at: now)
            ? data.readings.filter { ids.contains($0.key) } : [:]
        return ServerWidgetEntry(date: now, metrics: metrics, servers: servers, access: data.access,
                                 readings: readings, needsFirstServer: data.servers.isEmpty,
                                 failedChecks: data.failedChecks?.filter { ids.contains($0.key) } ?? [:])
    }

    func timeline(for configuration: Configuration, in context: Context) async -> Timeline<ServerWidgetEntry> {
        let entry = await snapshot(for: configuration, in: context)
        guard entry.isMonitor, !context.isPreview, !entry.servers.isEmpty else {
            return Timeline(entries: [entry], policy: .never)
        }
        guard !entry.needsPro else {
            return Timeline(entries: [entry], policy: .never)
        }
        let next = entry.date.addingTimeInterval(ServerWidgetData.interval)
        var entries = [entry]
        var reload = next
        if case .subscription(let until) = entry.access, until > entry.date {
            entries.append(ServerWidgetEntry(date: until, metrics: entry.metrics, servers: entry.servers,
                                             access: .verify, readings: [:]))
            reload = min(next, until)
        }
        // Expire status even when iOS defers the next background check.
        if entry.metrics.contains(.status) {
            let expiries = entry.servers.map { entry.lastCheck($0).addingTimeInterval(ServerWidgetData.interval) }
            for expiry in Set(expiries) where expiry > entry.date && entry.access.allowsStats(at: expiry) {
                var expired = entry
                expired.date = expiry
                entries.append(expired)
            }
            entries.sort { $0.date < $1.date }
        }
        let needsCheck = entry.servers.contains {
            $0.automaticChecks && entry.date.timeIntervalSince(entry.lastCheck($0)) >= ServerWidgetData.interval
        }
        if needsCheck || !entry.access.allowsStats(at: entry.date) {
            // Only a real timeline requests background work. Gallery and configuration previews never connect.
            let request = BGAppRefreshTaskRequest(identifier: ServerWidgetData.taskID)
            #if compiler(>=6.4)
            if #available(iOS 27, *) {
                try? await BGTaskScheduler.shared.submitTaskRequest(request)
            } else {
                try? BGTaskScheduler.shared.submit(request)
            }
            #else
            try? BGTaskScheduler.shared.submit(request)
            #endif
        }
        return Timeline(entries: entries, policy: .after(reload))
    }
}
#endif
