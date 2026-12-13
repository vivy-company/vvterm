import XCTest
@testable import VVTerm

extension TerminalAccessoryPreferencesManagerTests {
    func testLegacyProfileWithoutWriterReceivesApplicationWriterIdentity() throws {
        let profile = TerminalAccessoryProfile.defaultValue(lastWriterDeviceId: "legacy")
        let encoded = try JSONEncoder().encode(profile)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object.removeValue(forKey: "lastWriterDeviceId")
        defaults.set(
            try JSONSerialization.data(withJSONObject: object),
            forKey: persistenceKey
        )

        let manager = makeManager()

        XCTAssertEqual(manager.profile.lastWriterDeviceId, writerID)
    }

    func testTypedCloudResolutionAppliesOnlyAccessoryProfile() {
        let resolutionSource = TerminalAccessoryResolutionSourceStub()
        let manager = makeManager(
            resolutionSource: resolutionSource,
            startsSynchronization: true
        )
        let updatedAt = Date()
        let remote = TerminalAccessoryProfile(
            schemaVersion: TerminalAccessoryProfile.schemaVersion,
            layout: TerminalAccessoryLayout(
                version: 1,
                activeItems: Array(TerminalAccessoryProfile.defaultActiveItems.reversed()),
                updatedAt: updatedAt
            ),
            customActions: [],
            updatedAt: updatedAt,
            lastWriterDeviceId: "remote"
        )

        resolutionSource.publish(remote)

        XCTAssertEqual(manager.activeItems, Array(TerminalAccessoryProfile.defaultActiveItems.reversed()))
        XCTAssertEqual(manager.profile.lastWriterDeviceId, "remote")
    }

    func testForegroundAndSyncEnabledUseInjectedLifecycleAndSyncState() async {
        let cloud = TerminalAccessoryCloudStub()
        let queue = TerminalAccessoryMutationQueueSpy()
        let lifecycle = TerminalAccessorySyncLifecycleStub()
        var syncEnabled = false
        let manager = makeManager(
            cloud: cloud,
            queue: queue,
            lifecycle: lifecycle,
            isSyncEnabled: { syncEnabled },
            startsSynchronization: true
        )
        _ = manager
        lifecycle.publish(.foreground)
        XCTAssertEqual(cloud.syncCallCount, 0)

        let synced = expectation(description: "enabled lifecycle sync")
        let enabledDrained = expectation(description: "enabled lifecycle drain")
        cloud.onSync = { synced.fulfill() }
        queue.onDrain = { enabledDrained.fulfill() }
        syncEnabled = true
        lifecycle.publish(.syncEnabled)
        await fulfillment(of: [synced, enabledDrained], timeout: 1)

        XCTAssertEqual(cloud.syncCallCount, 1)
        XCTAssertEqual(queue.drainCount, 1)
    }

    func testDebounceCoalescesMutationsAndSyncDisabledCancelsPendingWork() async {
        let queue = TerminalAccessoryMutationQueueSpy()
        let lifecycle = TerminalAccessorySyncLifecycleStub()
        let debounce = TerminalAccessoryDebounceGate()
        let firstWait = expectation(description: "first debounce wait")
        debounce.onWait = { firstWait.fulfill() }
        let startupDrained = expectation(description: "startup drain")
        queue.onDrain = { startupDrained.fulfill() }
        let manager = makeManager(
            queue: queue,
            lifecycle: lifecycle,
            isSyncEnabled: { true },
            waitForSyncDebounce: debounce.wait,
            startsSynchronization: true
        )
        await fulfillment(of: [startupDrained], timeout: 1)
        queue.onDrain = nil

        manager.removeActiveItem(.system(.escape))
        await fulfillment(of: [firstWait], timeout: 1)
        let secondWait = expectation(description: "replacement debounce wait")
        debounce.onWait = { secondWait.fulfill() }
        manager.resetToDefaultLayout()
        await fulfillment(of: [secondWait], timeout: 1)
        let enqueued = expectation(description: "coalesced profile enqueue")
        queue.onEnqueue = { enqueued.fulfill() }
        debounce.releaseAll()
        await fulfillment(of: [enqueued], timeout: 1)
        XCTAssertEqual(queue.enqueuedProfiles.count, 1)

        let thirdWait = expectation(description: "pending disabled debounce")
        let thirdCancelled = expectation(description: "disabled debounce cancellation observed")
        debounce.onWait = { thirdWait.fulfill() }
        debounce.onCancel = { thirdCancelled.fulfill() }
        manager.removeActiveItem(.system(.tab))
        await fulfillment(of: [thirdWait], timeout: 1)
        lifecycle.publish(.syncDisabled)
        await fulfillment(of: [thirdCancelled], timeout: 1)
        debounce.releaseAll()
        await Task.yield()
        XCTAssertEqual(queue.enqueuedProfiles.count, 1)
    }

    func testQueueFailureDoesNotStartDrain() async {
        let queue = TerminalAccessoryMutationQueueSpy()
        queue.enqueueError = TerminalAccessoryMutationQueueTestError.rejected
        let attempted = expectation(description: "accessory enqueue attempted")
        queue.onEnqueue = { attempted.fulfill() }
        let manager = makeManager(
            queue: queue,
            isSyncEnabled: { true },
            waitForSyncDebounce: {},
            startsSynchronization: false
        )

        manager.removeActiveItem(.system(.escape))
        await fulfillment(of: [attempted], timeout: 1)
        await Task.yield()

        XCTAssertTrue(queue.enqueuedProfiles.isEmpty)
        XCTAssertEqual(queue.drainCount, 0)
    }

    func testBlockedStartupDoesNotRetainOwnerAndObservesCancellation() async {
        let cloud = TerminalAccessoryCloudStub()
        let queue = TerminalAccessoryMutationQueueSpy()
        let gate = TerminalAccessoryCloudGate()
        let started = expectation(description: "blocked startup began")
        let cancelled = expectation(description: "blocked startup cancelled")
        gate.onWait = { started.fulfill() }
        gate.onCancel = { cancelled.fulfill() }
        cloud.syncHandler = gate.wait
        var manager: TerminalAccessoryPreferencesManager? = makeManager(
            cloud: cloud,
            queue: queue,
            isSyncEnabled: { true },
            startsSynchronization: true
        )
        weak var releasedManager: TerminalAccessoryPreferencesManager?
        releasedManager = manager

        await fulfillment(of: [started], timeout: 1)
        manager = nil
        await fulfillment(of: [cancelled], timeout: 1)

        XCTAssertNil(releasedManager)
        XCTAssertEqual(queue.drainCount, 0)
        gate.resolve(TerminalAccessoryProfile.defaultValue(lastWriterDeviceId: "remote"))
    }

    func testBlockedDebounceDoesNotRetainOwnerAndObservesCancellation() async {
        let queue = TerminalAccessoryMutationQueueSpy()
        let debounce = TerminalAccessoryDebounceGate()
        let started = expectation(description: "blocked debounce began")
        let cancelled = expectation(description: "blocked debounce cancelled")
        debounce.onWait = { started.fulfill() }
        debounce.onCancel = { cancelled.fulfill() }
        var manager: TerminalAccessoryPreferencesManager? = makeManager(
            queue: queue,
            isSyncEnabled: { true },
            waitForSyncDebounce: debounce.wait
        )
        weak var releasedManager: TerminalAccessoryPreferencesManager?
        releasedManager = manager

        manager?.removeActiveItem(.system(.escape))
        await fulfillment(of: [started], timeout: 1)
        manager = nil
        await fulfillment(of: [cancelled], timeout: 1)

        XCTAssertNil(releasedManager)
        debounce.releaseAll()
        await Task.yield()
        XCTAssertTrue(queue.enqueuedProfiles.isEmpty)
    }

    func testSyncDisabledRejectsBlockedStartupCompletionAndSkipsDrain() async {
        let cloud = TerminalAccessoryCloudStub()
        let queue = TerminalAccessoryMutationQueueSpy()
        let lifecycle = TerminalAccessorySyncLifecycleStub()
        let gate = TerminalAccessoryCloudGate()
        let started = expectation(description: "blocked startup began")
        let cancelled = expectation(description: "blocked startup cancelled")
        gate.onWait = { started.fulfill() }
        gate.onCancel = { cancelled.fulfill() }
        cloud.syncHandler = gate.wait
        var syncEnabled = true
        let manager = makeManager(
            cloud: cloud,
            queue: queue,
            lifecycle: lifecycle,
            isSyncEnabled: { syncEnabled },
            startsSynchronization: true
        )
        let remoteUpdatedAt = Date(timeIntervalSince1970: 2)
        let remote = TerminalAccessoryProfile(
            schemaVersion: TerminalAccessoryProfile.schemaVersion,
            layout: TerminalAccessoryLayout(
                version: 1,
                activeItems: Array(TerminalAccessoryProfile.defaultActiveItems.reversed()),
                updatedAt: remoteUpdatedAt
            ),
            customActions: [],
            updatedAt: remoteUpdatedAt,
            lastWriterDeviceId: "remote"
        )

        await fulfillment(of: [started], timeout: 1)
        syncEnabled = false
        lifecycle.publish(.syncDisabled)
        await fulfillment(of: [cancelled], timeout: 1)
        gate.resolve(remote)
        await Task.yield()

        XCTAssertEqual(manager.profile.lastWriterDeviceId, writerID)
        XCTAssertNotEqual(
            manager.activeItems,
            Array(TerminalAccessoryProfile.defaultActiveItems.reversed())
        )
        XCTAssertEqual(queue.drainCount, 0)
    }

    func testDeinitRemovesInjectedLifecycleAndResolutionObservers() async {
        let lifecycle = TerminalAccessorySyncLifecycleStub()
        let resolutionSource = TerminalAccessoryResolutionSourceStub()
        let lifecycleRemoved = expectation(description: "lifecycle observer removed")
        let resolutionRemoved = expectation(description: "resolution observer removed")
        lifecycle.onRemove = { lifecycleRemoved.fulfill() }
        resolutionSource.onRemove = { resolutionRemoved.fulfill() }
        var manager: TerminalAccessoryPreferencesManager? = makeManager(
            lifecycle: lifecycle,
            resolutionSource: resolutionSource,
            startsSynchronization: true
        )
        weak var releasedManager: TerminalAccessoryPreferencesManager?
        releasedManager = manager

        manager = nil
        await fulfillment(of: [lifecycleRemoved, resolutionRemoved], timeout: 1)

        XCTAssertNil(releasedManager)
        XCTAssertEqual(lifecycle.removedObserverIDs.count, 1)
        XCTAssertEqual(resolutionSource.removedObserverIDs.count, 1)
    }

    func makeManager(
        profileStore: (any TerminalAccessoryProfilePersisting)? = nil,
        cloud: TerminalAccessoryCloudStub? = nil,
        queue: TerminalAccessoryMutationQueueSpy? = nil,
        lifecycle: TerminalAccessorySyncLifecycleStub? = nil,
        resolutionSource: TerminalAccessoryResolutionSourceStub? = nil,
        isSyncEnabled: @escaping () -> Bool = { false },
        now: @escaping () -> Date = Date.init,
        makeID: @escaping () -> UUID = UUID.init,
        waitForSyncDebounce: @escaping () async throws -> Void = {},
        startsSynchronization: Bool = false
    ) -> TerminalAccessoryPreferencesManager {
        let cloud = cloud ?? TerminalAccessoryCloudStub()
        let queue = queue ?? TerminalAccessoryMutationQueueSpy()
        let lifecycle = lifecycle ?? TerminalAccessorySyncLifecycleStub()
        let resolutionSource = resolutionSource ?? TerminalAccessoryResolutionSourceStub()
        return TerminalAccessoryPreferencesManager(
            dependencies: TerminalAccessoryPreferencesDependencies(
                profileStore: profileStore ?? UserDefaultsTerminalAccessoryProfileStore(
                    defaults: defaults,
                    key: persistenceKey
                ),
                cloud: cloud,
                mutationQueue: queue,
                syncLifecycle: lifecycle,
                resolutionSource: resolutionSource,
                writerID: writerID,
                isSyncEnabled: isSyncEnabled,
                now: now,
                makeID: makeID,
                waitForSyncDebounce: waitForSyncDebounce,
                startsSynchronization: startsSynchronization
            )
        )
    }
}
