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

nonisolated enum WidgetMetric: String, AppEnum {
    case overview, cpu, memory, gpu, storage

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Metric" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [.overview: "CPU + RAM", .cpu: "CPU", .memory: "RAM", .gpu: "GPU", .storage: "Storage"]
    }

    func value(in sample: WidgetReading) -> Double? {
        switch self {
        case .overview, .cpu: sample.cpu
        case .memory: sample.memory
        case .gpu: sample.gpu
        case .storage: sample.storage
        }
    }
}

@available(iOS 17, *)
protocol ServerPickingIntent {
    var servers: [WidgetServer]? { get }
    var monitorMetric: WidgetMetric? { get }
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
    var monitorMetric: WidgetMetric? { nil }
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
    @Parameter(title: "Metric", default: .overview) var metric: WidgetMetric
    var monitorMetric: WidgetMetric? { metric }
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
