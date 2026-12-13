import Combine
import Foundation
import Testing
@testable import VVTerm

struct PendingCloudKitSyncTests {
    @Test
    func queueSummaryPublishesEnqueueFailureAndRemoval() throws {
        let fixtures = PendingSyncFixtures()
        let storage = makeStorage()
        defer { storage.defaults.removePersistentDomain(forName: storage.suiteName) }
        let queue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults
        )
        var summaries: [PendingCloudKitQueueSummary] = []
        let observation = queue.summaryUpdates.sink { summaries.append($0) }
        defer { observation.cancel() }
        let mutation = PendingCloudKitMutation(
            payload: try .serverUpsert(fixtures.server)
        )

        try queue.enqueue(mutation)
        try queue.recordFailure(
            for: mutation,
            error: RetryTestError(),
            at: fixtures.createdAt
        )
        try queue.remove(mutation.id)

        #expect(summaries.count == 4)
        #expect(summaries[0] == .empty)
        #expect(summaries[1].pendingOperationCount == 1)
        #expect(!summaries[1].hasPendingFailure)
        #expect(summaries[2].pendingOperationCount == 1)
        #expect(summaries[2].hasPendingFailure)
        #expect(summaries[3] == .empty)
    }

    @Test
    func everySupportedMutationRoundTrips() throws {
        let fixtures = PendingSyncFixtures()

        for (index, payload) in try fixtures.supportedPayloads().enumerated() {
            let mutation = PendingCloudKitMutation(
                id: fixtures.mutationIDs[index],
                payload: payload,
                createdAt: fixtures.createdAt.addingTimeInterval(TimeInterval(index)),
                retryCount: index,
                nextRetryAt: fixtures.createdAt.addingTimeInterval(120),
                lastErrorCode: "error-\(index)",
                lastErrorDescription: "failure-\(index)"
            )

            let encoded = try JSONEncoder().encode(mutation)
            let decoded = try JSONDecoder().decode(PendingCloudKitMutation.self, from: encoded)

            #expect(decoded == mutation)
        }
    }

    @Test
    func previouslyPersistedAssociatedPayloadMigrates() throws {
        let storage = makeStorage()
        defer { storage.defaults.removePersistentDomain(forName: storage.suiteName) }
        let data = Data(#"""
        [
        {
          "id": "10000000-0000-0000-0000-000000000001",
          "payload": {
            "kind": "terminalThemeUpsert",
            "payload": {
              "id": "20000000-0000-0000-0000-000000000002",
              "name": "Durable Theme",
              "content": "background = #000000\nforeground = #FFFFFF\n",
              "updatedAt": 1234
            }
          },
          "createdAt": 1000,
          "retryCount": 2,
          "nextRetryAt": 1060,
          "lastErrorCode": "networkFailure",
          "lastErrorDescription": "offline"
        }
        ]
        """#.utf8)

        storage.defaults.set(data, forKey: storage.storageKey)
        let queue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults,
            legacyMigrator: CloudKitPendingMutationLegacyMigrator()
        )
        let mutation = try #require(queue.snapshot().first)
        let expectedTheme = TerminalTheme(
            id: UUID(uuidString: "20000000-0000-0000-0000-000000000002")!,
            name: "Durable Theme",
            content: "background = #000000\nforeground = #FFFFFF\n",
            updatedAt: Date(timeIntervalSinceReferenceDate: 1_234)
        )

        #expect(mutation.id == UUID(uuidString: "10000000-0000-0000-0000-000000000001"))
        let expectedPayload = try PendingCloudKitMutationPayload.terminalThemeUpsert(expectedTheme)
        #expect(mutation.payload == expectedPayload)
        #expect(mutation.createdAt == Date(timeIntervalSinceReferenceDate: 1_000))
        #expect(mutation.retryCount == 2)
        #expect(mutation.nextRetryAt == Date(timeIntervalSinceReferenceDate: 1_060))
        #expect(mutation.lastErrorCode == "networkFailure")
        #expect(mutation.lastErrorDescription == "offline")
    }

    @Test
    func migrationPersistenceFailureBlocksNewMutationsUntilRetry() throws {
        let fixtures = PendingSyncFixtures()
        let storage = makeRejectingStorage()
        defer { storage.defaults.removePersistentDomain(forName: storage.suiteName) }
        let legacyData = try JSONSerialization.data(
            withJSONObject: [try jsonObject(LegacyMutationFixture(
                id: fixtures.mutationIDs[0],
                entity: "server",
                operation: "upsert",
                entityKey: fixtures.server.id.uuidString,
                server: fixtures.server
            ))]
        )
        storage.defaults.set(legacyData, forKey: storage.storageKey)
        storage.defaults.rejectWrites = true

        let queue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults,
            legacyMigrator: CloudKitPendingMutationLegacyMigrator()
        )
        let newMutation = PendingCloudKitMutation(
            payload: try .workspaceUpsert(fixtures.workspace)
        )

        #expect(throws: PendingCloudKitSyncQueueError.self) {
            try queue.enqueue(newMutation)
        }
        #expect(throws: PendingCloudKitSyncQueueError.self) {
            try queue.remove(fixtures.mutationIDs[0])
        }
        #expect(queue.summary.health == .migrationBlocked)
        #expect(storage.defaults.data(forKey: storage.storageKey) == legacyData)

        storage.defaults.rejectWrites = false
        try queue.retryMigration()
        try queue.enqueue(newMutation)

        #expect(queue.snapshot().map(\.id) == [fixtures.mutationIDs[0], newMutation.id])
        #expect(queue.summary.health == .ready)
    }

    @Test
    func everyAssociatedLegacyPayloadMigratesWithoutQuarantine() throws {
        let fixtures = PendingSyncFixtures()
        let storage = makeStorage()
        defer { storage.defaults.removePersistentDomain(forName: storage.suiteName) }

        let legacyRecords = try fixtures.associatedLegacyRecords()
        storage.defaults.set(
            try JSONSerialization.data(withJSONObject: legacyRecords),
            forKey: storage.storageKey
        )

        let queue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults,
            legacyMigrator: CloudKitPendingMutationLegacyMigrator()
        )
        let expectedPayloads: [PendingCloudKitMutationPayload] = [
            try .serverUpsert(fixtures.server),
            try .serverDelete(fixtures.legacyDeletedServer),
            try .workspaceUpsert(fixtures.workspace),
            try .workspaceDelete(fixtures.deletedWorkspace),
            try .terminalThemeUpsert(fixtures.theme),
            try .terminalThemePreferenceUpsert(fixtures.themePreference),
            try .terminalAccessoryProfileUpsert(fixtures.accessoryProfile),
            try .statsPreferencesUpsert(fixtures.statsPreferences)
        ]

        #expect(queue.snapshot().map(\.payload) == expectedPayloads)
        #expect(queue.snapshot().map(\.id) == Array(fixtures.mutationIDs.prefix(8)))
        #expect(queue.snapshot().allSatisfy { $0.retryCount == 2 })
        #expect(queue.quarantineSnapshot().isEmpty)
    }

    @Test
    func everyValidLegacyCombinationMigratesWithoutQuarantine() throws {
        let fixtures = PendingSyncFixtures()
        let storage = makeStorage()
        defer { storage.defaults.removePersistentDomain(forName: storage.suiteName) }

        let legacyMutations = fixtures.validLegacyMutations
        storage.defaults.set(try JSONEncoder().encode(legacyMutations), forKey: storage.storageKey)

        let queue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults,
            legacyMigrator: CloudKitPendingMutationLegacyMigrator()
        )

        let expectedPayloads = try fixtures.migratedLegacyPayloads()
        #expect(queue.snapshot().map(\.payload) == expectedPayloads)
        #expect(queue.snapshot().map(\.id) == Array(fixtures.mutationIDs.prefix(9)))
        #expect(queue.snapshot().allSatisfy { $0.retryCount == 2 })
        #expect(queue.quarantineSnapshot().isEmpty)

        let reloadedQueue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults
        )
        #expect(reloadedQueue.snapshot() == queue.snapshot())
        #expect(reloadedQueue.quarantineSnapshot().isEmpty)
    }

    @Test
    func invalidLegacyRecordsAreQuarantinedWithoutLosingValidRecords() throws {
        let fixtures = PendingSyncFixtures()
        let storage = makeStorage()
        defer { storage.defaults.removePersistentDomain(forName: storage.suiteName) }

        let valid = LegacyMutationFixture(
            id: fixtures.mutationIDs[0],
            entity: "server",
            operation: "upsert",
            entityKey: fixtures.server.id.uuidString,
            server: fixtures.server
        )
        let missingPayload = LegacyMutationFixture(
            id: fixtures.mutationIDs[1],
            entity: "workspace",
            operation: "upsert",
            entityKey: fixtures.workspace.id.uuidString
        )
        let conflictingPayloads = LegacyMutationFixture(
            id: fixtures.mutationIDs[2],
            entity: "server",
            operation: "upsert",
            entityKey: fixtures.server.id.uuidString,
            server: fixtures.server,
            workspace: fixtures.workspace
        )
        let mismatchedEntityKey = LegacyMutationFixture(
            id: fixtures.mutationIDs[3],
            entity: "workspace",
            operation: "delete",
            entityKey: UUID().uuidString,
            workspace: fixtures.deletedWorkspace
        )
        let unsupportedDelete = LegacyMutationFixture(
            id: fixtures.mutationIDs[4],
            entity: "terminalAccessoryProfile",
            operation: "delete",
            entityKey: TerminalAccessoryProfile.recordName
        )

        let records: [Any] = try [
            valid,
            missingPayload,
            conflictingPayloads,
            mismatchedEntityKey,
            unsupportedDelete
        ].map(jsonObject) + ["unreadable legacy mutation"]
        let legacyData = try JSONSerialization.data(withJSONObject: records)
        storage.defaults.set(legacyData, forKey: storage.storageKey)

        let queue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults,
            legacyMigrator: CloudKitPendingMutationLegacyMigrator()
        )

        let expectedPayload = try PendingCloudKitMutationPayload.serverUpsert(fixtures.server)
        #expect(queue.snapshot().map(\.payload) == [expectedPayload])
        #expect(queue.quarantineSnapshot().count == 5)
        #expect(queue.summary.quarantinedOperationCount == 5)
        #expect(queue.summary.health == .ready)
        #expect(queue.quarantineSnapshot().allSatisfy { !$0.encodedLegacyRecord.isEmpty })
        #expect(queue.quarantineSnapshot().contains { $0.reason == .missingOrConflictingPayload })
        #expect(queue.quarantineSnapshot().contains { $0.reason == .mismatchedEntityKey })
        #expect(queue.quarantineSnapshot().contains { $0.reason == .unsupportedOperation })
        #expect(queue.quarantineSnapshot().contains { $0.reason == .unreadableLegacyRecord })

        let reloadedQueue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults
        )
        #expect(reloadedQueue.snapshot() == queue.snapshot())
        #expect(reloadedQueue.quarantineSnapshot() == queue.quarantineSnapshot())
    }
}
