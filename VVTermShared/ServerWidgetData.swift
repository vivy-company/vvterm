#if os(iOS)
import Foundation

nonisolated struct ServerWidgetRoute: Equatable, Sendable {
    enum Destination: String, CaseIterable, Sendable {
        case terminal, files, stats
    }

    let id: UUID
    let destination: Destination

    init(id: UUID, destination: Destination) {
        self.id = id
        self.destination = destination
    }

    init?(url: URL) {
        guard let destination = Destination(rawValue: url.host() ?? ""),
              let id = UUID(uuidString: url.lastPathComponent) else { return nil }
        self.init(id: id, destination: destination)
        guard self.url == url else { return nil }
    }

    var url: URL? {
        URL(string: "vvterm-widget://\(destination.rawValue)/\(id.uuidString)")
    }
}

nonisolated struct WidgetServer: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let name: String?
    let context: String?
    let supportsSSH: Bool
    let automaticChecks: Bool

    var label: String { name ?? "•••• \(id.uuidString.prefix(4))" }
}

nonisolated enum WidgetCheck: Equatable, Sendable {
    case online, failed, unknown

    init(reading: WidgetReading?, failure: Date?, at now: Date) {
        let success = reading?.date ?? .distantPast
        let last = max(success, failure ?? .distantPast)
        guard last <= now, now.timeIntervalSince(last) < ServerWidgetData.interval else {
            self = .unknown
            return
        }
        self = last == success ? .online : .failed
    }
}

nonisolated struct WidgetReading: Codable, Equatable, Sendable {
    let date: Date
    let cpu: Double
    let memory: Double
    let uptime: TimeInterval?
    var memoryCapacity: UInt64?
    var gpu: Double?
    var storage: Double?
    var network: Network?

    struct Network: Codable, Equatable, Sendable {
        let download: UInt64
        let upload: UInt64
    }

    func isValid(at now: Date) -> Bool {
        date <= now && date.timeIntervalSince1970 > 0 &&
            (0...100).contains(cpu) && (0...100).contains(memory) &&
            (gpu.map { (0...100).contains($0) } ?? true) &&
            (storage.map { (0...100).contains($0) } ?? true) &&
            (uptime.map { $0.isFinite && $0 > 0 } ?? true)
    }
}

nonisolated enum WidgetStatsAccess: Codable, Equatable, Sendable {
    case free, expired, verify, lifetime
    case subscription(until: Date)

    func allowsStats(at now: Date) -> Bool {
        switch self {
        case .lifetime: true
        case .subscription(let until): now < until
        case .free, .expired, .verify: false
        }
    }
}

nonisolated struct ServerWidgetData: Codable, Equatable, Sendable {
    static let interval: TimeInterval = 30 * 60
    static let maximumServers = 2048
    static let maximumHistories = 256
    static let historyLimit = 12
    static let plansURL = URL(string: "vvterm-widget://pro")
    static let taskID = "app.vivy.VivyTerm.widgetStats"
    static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.app.vivy.VivyTerm.widgets")?
            .appending(path: "Library/Caches/ServerWidgets.json")
    }

    var servers: [WidgetServer] = []
    var access: WidgetStatsAccess = .verify
    var readings: [UUID: [WidgetReading]] = [:]
    var failedChecks: [UUID: Date]?

    func lastCheck(_ id: UUID) -> Date {
        max(readings[id]?.last?.date ?? .distantPast, failedChecks?[id] ?? .distantPast)
    }

    static func read(from file: URL? = file) -> Self {
        guard let file, let handle = try? FileHandle(forReadingFrom: file) else { return Self() }
        defer { try? handle.close() }
        let limit = 4 * 1024 * 1024
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit,
              let value = try? JSONDecoder().decode(Self.self, from: data),
              (value.failedChecks?.count ?? 0) <= maximumServers,
              value.servers.count <= maximumServers, value.readings.count <= maximumHistories,
              value.readings.values.allSatisfy({ $0.count <= historyLimit }) else { return Self() }
        return value
    }

    func save(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
#endif
