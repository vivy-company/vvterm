import Foundation

struct StatsTab: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: UUID
    let serverId: UUID
    let createdAt: Date

    init(
        id: UUID = UUID(),
        serverId: UUID,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.serverId = serverId
        self.createdAt = createdAt
    }
}

struct StatsTabSnapshot: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let tabsByServer: [String: StatsTab]

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        tabsByServer: [String: StatsTab]
    ) {
        self.schemaVersion = schemaVersion
        self.tabsByServer = tabsByServer
    }
}
