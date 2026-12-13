import Combine
import Foundation
import Testing
@testable import VVTerm

extension PendingCloudKitSyncTests {
    @Test
    func retryCountAndExponentialDelaySaturate() throws {
        let fixtures = PendingSyncFixtures()
        let now = Date(timeIntervalSinceReferenceDate: 50_000)
        let error = RetryTestError()

        let firstFailure = PendingCloudKitMutation(
            payload: try .serverUpsert(fixtures.server)
        ).withFailure(error: error, at: now)
        #expect(firstFailure.retryCount == 1)
        #expect(firstFailure.nextRetryAt == now.addingTimeInterval(30))

        let negativeCount = PendingCloudKitMutation(
            payload: try .serverUpsert(fixtures.server),
            retryCount: Int.min
        )
        #expect(negativeCount.retryCount == 0)

        let cappedDelay = PendingCloudKitMutation(
            payload: try .serverUpsert(fixtures.server),
            retryCount: 7
        ).withFailure(error: error, at: now)
        #expect(cappedDelay.retryCount == 8)
        #expect(cappedDelay.nextRetryAt == now.addingTimeInterval(3_600))

        let saturatedCount = PendingCloudKitMutation(
            payload: try .serverUpsert(fixtures.server),
            retryCount: Int.max
        )
        #expect(saturatedCount.retryCount == PendingCloudKitMutation.maximumRetryCount)

        let saturatedFailure = saturatedCount.withFailure(error: error, at: now)
        #expect(saturatedFailure.retryCount == PendingCloudKitMutation.maximumRetryCount)
        #expect(saturatedFailure.nextRetryAt == now.addingTimeInterval(3_600))
    }

    @Test
    func enqueueCoalescesOnlyTheSameEntityAndKey() throws {
        let fixtures = PendingSyncFixtures()
        let storage = makeStorage()
        defer { storage.defaults.removePersistentDomain(forName: storage.suiteName) }
        let queue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults
        )

        try queue.enqueue(PendingCloudKitMutation(payload: .serverUpsert(fixtures.server)))
        try queue.enqueue(
            PendingCloudKitMutation(payload: .workspaceUpsert(fixtures.workspaceWithServerID))
        )
        try queue.enqueue(PendingCloudKitMutation(payload: .serverDelete(fixtures.deletedServer)))

        let firstExpectedPayloads = [
            try PendingCloudKitMutationPayload.workspaceUpsert(fixtures.workspaceWithServerID),
            try PendingCloudKitMutationPayload.serverDelete(fixtures.deletedServer)
        ]
        #expect(queue.snapshot().map(\.payload) == firstExpectedPayloads)

        try queue.enqueue(
            PendingCloudKitMutation(
                payload: .workspaceDelete(fixtures.deletedWorkspaceWithServerID)
            )
        )
        let finalExpectedPayloads = [
            try PendingCloudKitMutationPayload.serverDelete(fixtures.deletedServer),
            try PendingCloudKitMutationPayload.workspaceDelete(fixtures.deletedWorkspaceWithServerID)
        ]
        #expect(queue.snapshot().map(\.payload) == finalExpectedPayloads)

        let reloadedQueue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults
        )
        #expect(reloadedQueue.snapshot() == queue.snapshot())
    }

    @Test
    func atomicBatchCoalescesAllMutationsBeforeOnePersistedSnapshot() throws {
        let fixtures = PendingSyncFixtures()
        let storage = makeStorage()
        defer { storage.defaults.removePersistentDomain(forName: storage.suiteName) }
        let queue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults
        )
        try queue.enqueue(PendingCloudKitMutation(payload: .serverUpsert(fixtures.server)))
        try queue.enqueue(
            PendingCloudKitMutation(payload: .workspaceUpsert(fixtures.workspaceWithServerID))
        )

        try queue.enqueueAtomically([
            PendingCloudKitMutation(payload: .serverDelete(fixtures.deletedServer)),
            PendingCloudKitMutation(
                payload: .workspaceDelete(fixtures.deletedWorkspaceWithServerID)
            )
        ])

        let expectedPayloads = [
            try PendingCloudKitMutationPayload.serverDelete(fixtures.deletedServer),
            try PendingCloudKitMutationPayload.workspaceDelete(fixtures.deletedWorkspaceWithServerID)
        ]
        #expect(queue.snapshot().map(\.payload) == expectedPayloads)
        let reloadedQueue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults
        )
        #expect(reloadedQueue.snapshot() == queue.snapshot())
    }

    @Test
    func enqueuePersistenceFailureLeavesMemoryAndDiskUnchanged() throws {
        let fixtures = PendingSyncFixtures()
        let storage = makeRejectingStorage()
        defer { storage.defaults.removePersistentDomain(forName: storage.suiteName) }
        let queue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults
        )
        let original = PendingCloudKitMutation(payload: try .serverUpsert(fixtures.server))
        try queue.enqueue(original)

        storage.defaults.rejectWrites = true
        #expect(throws: PendingCloudKitSyncQueueError.self) {
            try queue.enqueue(
                PendingCloudKitMutation(payload: .workspaceUpsert(fixtures.workspace))
            )
        }

        #expect(queue.snapshot() == [original])
        storage.defaults.rejectWrites = false
        let reloadedQueue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults
        )
        #expect(reloadedQueue.snapshot() == [original])
    }

    @Test
    func removalPersistenceFailureLeavesMemoryAndDiskUnchanged() throws {
        let fixtures = PendingSyncFixtures()
        let storage = makeRejectingStorage()
        defer { storage.defaults.removePersistentDomain(forName: storage.suiteName) }
        let queue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults
        )
        let mutation = PendingCloudKitMutation(payload: try .serverUpsert(fixtures.server))
        try queue.enqueue(mutation)

        storage.defaults.rejectWrites = true
        #expect(throws: PendingCloudKitSyncQueueError.self) {
            try queue.remove(mutation.id)
        }

        #expect(queue.snapshot() == [mutation])
        storage.defaults.rejectWrites = false
        let reloadedQueue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults
        )
        #expect(reloadedQueue.snapshot() == [mutation])
    }

    @Test
    func retryPersistenceFailureLeavesMemoryAndDiskUnchanged() throws {
        let fixtures = PendingSyncFixtures()
        let storage = makeRejectingStorage()
        defer { storage.defaults.removePersistentDomain(forName: storage.suiteName) }
        let queue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults
        )
        let mutation = PendingCloudKitMutation(payload: try .serverUpsert(fixtures.server))
        try queue.enqueue(mutation)

        storage.defaults.rejectWrites = true
        #expect(throws: PendingCloudKitSyncQueueError.self) {
            try queue.recordFailure(
                for: mutation,
                error: RetryTestError(),
                at: fixtures.createdAt
            )
        }

        #expect(queue.snapshot() == [mutation])
        storage.defaults.rejectWrites = false
        let reloadedQueue = PendingCloudKitSyncQueue(
            storageKey: storage.storageKey,
            defaults: storage.defaults
        )
        #expect(reloadedQueue.snapshot() == [mutation])
    }

    @Test
    func drainOrderPreservesDependenciesAndDefersDeletes() throws {
        let fixtures = PendingSyncFixtures()
        let mutations = try fixtures.supportedPayloads().reversed().enumerated().map { index, payload in
            PendingCloudKitMutation(
                id: fixtures.mutationIDs[index],
                payload: payload,
                createdAt: fixtures.createdAt
            )
        }

        let orderedPayloads = mutations
            .sorted(by: PendingCloudKitMutation.drainsBefore)
            .map(\.payload)

        let expectedDrainOrder = try fixtures.payloadsInDrainOrder()
        #expect(orderedPayloads == expectedDrainOrder)

        let later = PendingCloudKitMutation(
            id: fixtures.mutationIDs[1],
            payload: try .terminalThemeUpsert(fixtures.theme),
            createdAt: fixtures.createdAt.addingTimeInterval(1)
        )
        let earlier = PendingCloudKitMutation(
            id: fixtures.mutationIDs[2],
            payload: try .terminalThemeUpsert(fixtures.theme),
            createdAt: fixtures.createdAt
        )
        #expect([later, earlier].sorted(by: PendingCloudKitMutation.drainsBefore) == [earlier, later])

        let lowerID = PendingCloudKitMutation(
            id: fixtures.mutationIDs[0],
            payload: try .terminalThemeUpsert(fixtures.theme),
            createdAt: fixtures.createdAt
        )
        let higherID = PendingCloudKitMutation(
            id: fixtures.mutationIDs[1],
            payload: try .terminalThemeUpsert(fixtures.theme),
            createdAt: fixtures.createdAt
        )
        #expect(
            [higherID, lowerID].sorted(by: PendingCloudKitMutation.drainsBefore) == [lowerID, higherID]
        )
    }
}
