#if os(iOS)
import AppIntents
import Foundation
import WidgetKit

@available(iOS 17, *)
nonisolated extension WidgetServer: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Server" }
    static var defaultQuery: WidgetServerQuery { WidgetServerQuery() }

    var displayRepresentation: DisplayRepresentation {
        guard let context else { return DisplayRepresentation(title: "\(label)") }
        return DisplayRepresentation(title: "\(label)", subtitle: "\(context)")
    }
}

@available(iOS 17, *)
nonisolated struct WidgetServerQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [WidgetServer] {
        let servers = ServerWidgetData.read().servers
        return identifiers.compactMap { id in servers.first { $0.id == id } }
    }

    func suggestedEntities() async throws -> [WidgetServer] {
        ServerWidgetData.read().servers
    }

    func entities(matching string: String) async throws -> [WidgetServer] {
        try await suggestedEntities().filter {
            string.isEmpty || $0.label.localizedStandardContains(string) ||
                $0.context?.localizedStandardContains(string) == true
        }
    }
}

nonisolated enum WidgetMetric: String, AppEntity, CaseIterable {
    case cpu, memory, gpu, storage, network, status, uptime

    var id: String { rawValue }
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Metric" }
    static var defaultQuery: Query { Query() }
    var displayRepresentation: DisplayRepresentation {
        switch self {
        case .cpu: "CPU"
        case .memory: "RAM"
        case .gpu: "GPU"
        case .storage: "Storage"
        case .network: "Network"
        case .status: "Status"
        case .uptime: "Uptime"
        }
    }

    struct Query: EntityQuery {
        func entities(for identifiers: [String]) async throws -> [WidgetMetric] {
            identifiers.compactMap(WidgetMetric.init(rawValue:))
        }

        func suggestedEntities() async throws -> [WidgetMetric] { WidgetMetric.allCases }
    }

    func value(in sample: WidgetReading) -> Double? {
        switch self {
        case .cpu: sample.cpu
        case .memory: sample.memory
        case .gpu: sample.gpu
        case .storage: sample.storage
        case .network, .status, .uptime: nil
        }
    }
}

@available(iOS 17, *)
protocol ServerPickingIntent {
    var servers: [WidgetServer]? { get }
    func monitorMetrics(for family: WidgetFamily) -> [WidgetMetric]
}

// App Intents requires a literal size dictionary on each parameter.
@available(iOS 17, *)
struct ShortcutWidgetIntent: WidgetConfigurationIntent, ServerPickingIntent {
    nonisolated static var title: LocalizedStringResource { "Choose servers" }
    nonisolated static var isDiscoverable: Bool { false }
    @Parameter(title: "Servers", size: [
        .accessoryInline: 1, .accessoryCircular: 1, .accessoryRectangular: 1,
        .systemSmall: 1, .systemMedium: 1, .systemLarge: .init(min: 1, max: 3),
        .systemExtraLarge: .init(min: 1, max: 6)
    ])
    var servers: [WidgetServer]?
    func monitorMetrics(for family: WidgetFamily) -> [WidgetMetric] { [] }
}

@available(iOS 17, *)
struct ServerWidgetIntent: WidgetConfigurationIntent, ServerPickingIntent {
    nonisolated static var title: LocalizedStringResource { "System Monitor" }
    nonisolated static var isDiscoverable: Bool { false }
    @Parameter(title: "Servers", size: [
        .accessoryInline: 1, .accessoryCircular: 1, .accessoryRectangular: 1,
        .systemSmall: 1, .systemMedium: 1, .systemLarge: .init(min: 1, max: 3),
        .systemExtraLarge: .init(min: 1, max: 6)
    ])
    var servers: [WidgetServer]?

    @Parameter(title: "Metrics", default: [.cpu, .memory], size: [
        .accessoryInline: 1, .accessoryCircular: 1, .accessoryRectangular: .init(min: 1, max: 2),
        .systemSmall: .init(min: 1, max: 2), .systemMedium: .init(min: 1, max: 3),
        .systemLarge: .init(min: 1, max: 4), .systemExtraLarge: .init(min: 1, max: 4)
    ])
    var metrics: [WidgetMetric]

    func monitorMetrics(for family: WidgetFamily) -> [WidgetMetric] {
        // Resizing can leave a selection from a larger family in the intent.
        let limit: Int
        switch family {
        case .accessoryInline, .accessoryCircular: limit = 1
        case .accessoryRectangular, .systemSmall: limit = 2
        case .systemMedium: limit = 3
        default: limit = 4
        }
        let requested = metrics.isEmpty ? [.cpu, .memory] : metrics
        var result: [WidgetMetric] = []
        for metric in requested where !result.contains(metric) {
            result.append(metric)
            if result.count == limit { break }
        }
        return result
    }
}

@available(iOS 17, *)
extension ServerPickingIntent {
    func selection(for family: WidgetFamily) -> [UUID] {
        let limit: Int
        switch family {
        case .systemSmall, .systemMedium, .accessoryCircular, .accessoryInline, .accessoryRectangular: limit = 1
        case .systemLarge: limit = 3
        default: limit = 6
        }
        var seen = Set<UUID>()
        return (servers ?? []).prefix(limit).compactMap { seen.insert($0.id).inserted ? $0.id : nil }
    }
}
#endif
