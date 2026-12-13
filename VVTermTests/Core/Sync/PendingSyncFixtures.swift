import Combine
import Foundation
import Testing
@testable import VVTerm

struct PendingSyncFixtures {
    let createdAt = Date(timeIntervalSinceReferenceDate: 10_000)
    let mutationIDs = (1...12).map {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", $0))!
    }

    let initialWorkspace: Workspace
    let workspace: Workspace
    let deletedWorkspace: Workspace
    let server: Server
    let deletedServer: Server
    let legacyDeletedServer: Server
    let workspaceWithServerID: Workspace
    let deletedWorkspaceWithServerID: Workspace
    let theme: TerminalTheme
    let legacyDeletedTheme: TerminalTheme
    let themePreference: TerminalThemePreference
    let accessoryProfile: TerminalAccessoryProfile
    let statsPreferences: StatsPreferences

    init() {
        let createdAt = Date(timeIntervalSinceReferenceDate: 10_000)
        let workspaceID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
        let deletedWorkspaceID = UUID(uuidString: "10000000-0000-0000-0000-000000000002")!
        let serverID = UUID(uuidString: "20000000-0000-0000-0000-000000000001")!

        initialWorkspace = Workspace(
            id: InitialWorkspaceBootstrapState.workspaceID,
            name: "My Servers",
            createdAt: createdAt,
            updatedAt: createdAt
        )
        workspace = Workspace(
            id: workspaceID,
            name: "Primary",
            createdAt: createdAt,
            updatedAt: createdAt
        )
        deletedWorkspace = Workspace(
            id: deletedWorkspaceID,
            name: "Removed",
            createdAt: createdAt,
            updatedAt: createdAt.addingTimeInterval(1)
        )
        server = Server(
            id: serverID,
            workspaceId: workspaceID,
            name: "Production",
            host: "example.test",
            username: "tester",
            createdAt: createdAt,
            updatedAt: createdAt
        )
        deletedServer = Server(
            id: serverID,
            workspaceId: workspaceID,
            name: "Production",
            host: "example.test",
            username: "tester",
            createdAt: createdAt,
            updatedAt: createdAt.addingTimeInterval(1)
        )
        legacyDeletedServer = Server(
            id: UUID(uuidString: "20000000-0000-0000-0000-000000000002")!,
            workspaceId: workspaceID,
            name: "Legacy Removed",
            host: "removed.example.test",
            username: "tester",
            createdAt: createdAt,
            updatedAt: createdAt.addingTimeInterval(1)
        )
        workspaceWithServerID = Workspace(
            id: serverID,
            name: "Same UUID, different entity",
            createdAt: createdAt,
            updatedAt: createdAt
        )
        deletedWorkspaceWithServerID = Workspace(
            id: serverID,
            name: "Same UUID, deleted",
            createdAt: createdAt,
            updatedAt: createdAt.addingTimeInterval(1)
        )
        theme = TerminalTheme(
            id: UUID(uuidString: "30000000-0000-0000-0000-000000000001")!,
            name: "Queue Theme",
            content: "[colors]\nbackground = '#000000'",
            updatedAt: createdAt
        )
        legacyDeletedTheme = TerminalTheme(
            id: UUID(uuidString: "30000000-0000-0000-0000-000000000002")!,
            name: "Legacy Delete",
            content: "[colors]\nbackground = '#111111'",
            updatedAt: createdAt.addingTimeInterval(1),
            deletedAt: createdAt.addingTimeInterval(1)
        )
        themePreference = TerminalThemePreference(
            darkThemeName: "Queue Theme",
            lightThemeName: "Queue Theme",
            usePerAppearanceTheme: false,
            updatedAt: createdAt
        )
        accessoryProfile = TerminalAccessoryProfile(
            schemaVersion: TerminalAccessoryProfile.schemaVersion,
            layout: TerminalAccessoryLayout(
                version: 1,
                activeItems: [],
                updatedAt: createdAt
            ),
            customActions: [],
            updatedAt: createdAt,
            lastWriterDeviceId: "test-device"
        )
        statsPreferences = StatsPreferences(
            style: .classic,
            blocks: [],
            updatedAt: createdAt,
            lastWriterDeviceId: "test-device"
        )
    }

    func supportedPayloads() throws -> [PendingCloudKitMutationPayload] {
        [
            try .serverUpsert(server),
            try .serverDelete(deletedServer),
            try .initialWorkspaceCreate(initialWorkspace),
            try .workspaceUpsert(workspace),
            try .workspaceDelete(deletedWorkspace),
            try .terminalThemeUpsert(theme),
            try .terminalThemePreferenceUpsert(themePreference),
            try .terminalAccessoryProfileUpsert(accessoryProfile),
            try .statsPreferencesUpsert(statsPreferences)
        ]
    }

    func payloadsInDrainOrder() throws -> [PendingCloudKitMutationPayload] {
        [
            try .workspaceUpsert(workspace),
            try .initialWorkspaceCreate(initialWorkspace),
            try .serverUpsert(server),
            try .terminalThemeUpsert(theme),
            try .terminalThemePreferenceUpsert(themePreference),
            try .terminalAccessoryProfileUpsert(accessoryProfile),
            try .statsPreferencesUpsert(statsPreferences),
            try .serverDelete(deletedServer),
            try .workspaceDelete(deletedWorkspace)
        ]
    }

    var validLegacyMutations: [LegacyMutationFixture] {
        [
            LegacyMutationFixture(
                id: mutationIDs[0],
                entity: "server",
                operation: "upsert",
                entityKey: server.id.uuidString,
                server: server
            ),
            LegacyMutationFixture(
                id: mutationIDs[1],
                entity: "server",
                operation: "delete",
                entityKey: legacyDeletedServer.id.uuidString,
                server: legacyDeletedServer
            ),
            LegacyMutationFixture(
                id: mutationIDs[2],
                entity: "workspace",
                operation: "upsert",
                entityKey: workspace.id.uuidString,
                workspace: workspace
            ),
            LegacyMutationFixture(
                id: mutationIDs[3],
                entity: "workspace",
                operation: "delete",
                entityKey: deletedWorkspace.id.uuidString,
                workspace: deletedWorkspace
            ),
            LegacyMutationFixture(
                id: mutationIDs[4],
                entity: "terminalTheme",
                operation: "upsert",
                entityKey: theme.id.uuidString,
                terminalTheme: theme
            ),
            LegacyMutationFixture(
                id: mutationIDs[5],
                entity: "terminalTheme",
                operation: "delete",
                entityKey: legacyDeletedTheme.id.uuidString,
                terminalTheme: legacyDeletedTheme
            ),
            LegacyMutationFixture(
                id: mutationIDs[6],
                entity: "terminalThemePreference",
                operation: "upsert",
                entityKey: TerminalThemePreference.recordName,
                terminalThemePreference: themePreference
            ),
            LegacyMutationFixture(
                id: mutationIDs[7],
                entity: "terminalAccessoryProfile",
                operation: "upsert",
                entityKey: TerminalAccessoryProfile.recordName,
                terminalAccessoryProfile: accessoryProfile
            ),
            LegacyMutationFixture(
                id: mutationIDs[8],
                entity: "statsPreferences",
                operation: "upsert",
                entityKey: StatsPreferences.recordName,
                statsPreferences: statsPreferences
            )
        ]
    }

    func migratedLegacyPayloads() throws -> [PendingCloudKitMutationPayload] {
        [
            try .serverUpsert(server),
            try .serverDelete(legacyDeletedServer),
            try .workspaceUpsert(workspace),
            try .workspaceDelete(deletedWorkspace),
            try .terminalThemeUpsert(theme),
            try .terminalThemeUpsert(legacyDeletedTheme),
            try .terminalThemePreferenceUpsert(themePreference),
            try .terminalAccessoryProfileUpsert(accessoryProfile),
            try .statsPreferencesUpsert(statsPreferences)
        ]
    }

    func associatedLegacyRecords() throws -> [Any] {
        [
            try associatedLegacyRecord(
                id: mutationIDs[0],
                kind: "serverUpsert",
                value: server
            ),
            try associatedLegacyRecord(
                id: mutationIDs[1],
                kind: "serverDelete",
                value: legacyDeletedServer
            ),
            try associatedLegacyRecord(
                id: mutationIDs[2],
                kind: "workspaceUpsert",
                value: workspace
            ),
            try associatedLegacyRecord(
                id: mutationIDs[3],
                kind: "workspaceDelete",
                value: deletedWorkspace
            ),
            try associatedLegacyRecord(
                id: mutationIDs[4],
                kind: "terminalThemeUpsert",
                value: theme
            ),
            try associatedLegacyRecord(
                id: mutationIDs[5],
                kind: "terminalThemePreferenceUpsert",
                value: themePreference
            ),
            try associatedLegacyRecord(
                id: mutationIDs[6],
                kind: "terminalAccessoryProfileUpsert",
                value: accessoryProfile
            ),
            try associatedLegacyRecord(
                id: mutationIDs[7],
                kind: "statsPreferencesUpsert",
                value: statsPreferences
            )
        ]
    }
}

struct LegacyMutationFixture: Encodable {
    let id: UUID
    let entity: String
    let operation: String
    let entityKey: String
    var server: Server? = nil
    var workspace: Workspace? = nil
    var terminalTheme: TerminalTheme? = nil
    var terminalThemePreference: TerminalThemePreference? = nil
    var terminalAccessoryProfile: TerminalAccessoryProfile? = nil
    var statsPreferences: StatsPreferences? = nil
    var createdAt = Date(timeIntervalSinceReferenceDate: 10_000)
    var retryCount = 2
    var nextRetryAt: Date? = Date(timeIntervalSinceReferenceDate: 10_120)
    var lastErrorCode: String? = "legacy-error"
    var lastErrorDescription: String? = "Legacy failure"
}

struct RetryTestError: Error {}

func jsonObject(_ fixture: LegacyMutationFixture) throws -> Any {
    let encoded = try JSONEncoder().encode(fixture)
    return try JSONSerialization.jsonObject(with: encoded)
}

private func associatedLegacyRecord<Value: Encodable>(
    id: UUID,
    kind: String,
    value: Value
) throws -> Any {
    let valueData = try JSONEncoder().encode(value)
    let valueObject = try JSONSerialization.jsonObject(with: valueData)
    return [
        "id": id.uuidString,
        "payload": [
            "kind": kind,
            "payload": valueObject
        ],
        "createdAt": 10_000,
        "retryCount": 2,
        "nextRetryAt": 10_120,
        "lastErrorCode": "legacy-error",
        "lastErrorDescription": "Legacy failure"
    ]
}

func makeStorage() -> (suiteName: String, storageKey: String, defaults: UserDefaults) {
    let suiteName = "PendingCloudKitSyncTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (suiteName, "pending-mutations", defaults)
}

final class WriteRejectingUserDefaults: UserDefaults {
    var rejectWrites = false

    override func set(_ value: Any?, forKey defaultName: String) {
        guard !rejectWrites else { return }
        super.set(value, forKey: defaultName)
    }
}

func makeRejectingStorage() -> (
    suiteName: String,
    storageKey: String,
    defaults: WriteRejectingUserDefaults
) {
    let suiteName = "PendingCloudKitSyncTests.rejecting.\(UUID().uuidString)"
    let defaults = WriteRejectingUserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (suiteName, "pending-mutations", defaults)
}
