import Combine
import XCTest
@testable import VVTerm

extension TerminalThemePersistenceTests {
    func testPreferenceDebounceCoalescesAndSyncDisabledCancelsPendingWork() async throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cloud = TerminalThemeCloudStub()
        cloud.preference = TerminalThemePreference(
            darkThemeName: "Aizen Dark",
            lightThemeName: "Aizen Light",
            usePerAppearanceTheme: true,
            updatedAt: .distantPast
        )
        let queue = TerminalThemeMutationQueueSpy()
        let lifecycle = TerminalThemeSyncLifecycleStub()
        let preferenceChanges = TerminalThemePreferenceChangeSourceStub()
        let debounce = TerminalThemeDebounceGate()
        let startupDrained = expectation(description: "startup drain")
        queue.onDrain = { startupDrained.fulfill() }
        let manager = makeManager(
            defaults: defaults,
            cloud: cloud,
            queue: queue,
            lifecycle: lifecycle,
            preferenceChanges: preferenceChanges,
            isSyncEnabled: { true },
            waitForPreferenceSyncDebounce: debounce.wait,
            startsSynchronization: true
        )
        _ = manager
        await fulfillment(of: [startupDrained], timeout: 1)
        queue.reset()

        let firstWait = expectation(description: "first preference debounce")
        debounce.onWait = { firstWait.fulfill() }
        defaults.set("Aizen Light", forKey: persistenceKeys.darkTheme)
        preferenceChanges.publish()
        await fulfillment(of: [firstWait], timeout: 1)

        let secondWait = expectation(description: "replacement preference debounce")
        debounce.onWait = { secondWait.fulfill() }
        defaults.set("Aizen Dark", forKey: persistenceKeys.darkTheme)
        preferenceChanges.publish()
        await fulfillment(of: [secondWait], timeout: 1)
        let enqueued = expectation(description: "coalesced preference enqueue")
        queue.onPreferenceEnqueue = { enqueued.fulfill() }
        debounce.releaseAll()
        await fulfillment(of: [enqueued], timeout: 1)
        XCTAssertEqual(queue.enqueuedPreferences.count, 1)

        let thirdWait = expectation(description: "pending disabled preference")
        let thirdCancelled = expectation(description: "disabled preference cancellation observed")
        debounce.onWait = { thirdWait.fulfill() }
        debounce.onCancel = { thirdCancelled.fulfill() }
        defaults.set("Aizen Light", forKey: persistenceKeys.darkTheme)
        preferenceChanges.publish()
        await fulfillment(of: [thirdWait], timeout: 1)
        lifecycle.publish(.syncDisabled)
        await fulfillment(of: [thirdCancelled], timeout: 1)
        debounce.releaseAll()
        await Task.yield()
        XCTAssertEqual(queue.enqueuedPreferences.count, 1)
    }

    func testPreferenceQueueFailureDoesNotStartDrain() async throws {
        let suiteName = "TerminalThemePersistenceTests.queueFailure.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let queue = TerminalThemeMutationQueueSpy()
        let preferenceChanges = TerminalThemePreferenceChangeSourceStub()
        let startupDrained = expectation(description: "startup drain")
        queue.onDrain = { startupDrained.fulfill() }
        let manager = makeManager(
            defaults: defaults,
            queue: queue,
            preferenceChanges: preferenceChanges,
            isSyncEnabled: { true },
            waitForPreferenceSyncDebounce: {},
            startsSynchronization: true
        )
        await fulfillment(of: [startupDrained], timeout: 1)
        queue.reset()

        queue.enqueueError = TerminalThemeMutationQueueTestError.rejected
        let attempted = expectation(description: "preference enqueue attempted")
        queue.onPreferenceEnqueue = { attempted.fulfill() }

        defaults.set("Aizen Light", forKey: persistenceKeys.darkTheme)
        preferenceChanges.publish()
        await fulfillment(of: [attempted], timeout: 1)
        await Task.yield()

        _ = manager
        XCTAssertTrue(queue.enqueuedPreferences.isEmpty)
        XCTAssertEqual(queue.drainCount, 0)
    }

    func testBlockedStartupDoesNotRetainOwnerAndObservesCancellation() async throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cloud = TerminalThemeCloudStub()
        let queue = TerminalThemeMutationQueueSpy()
        let gate = TerminalThemeCloudGate()
        let started = expectation(description: "blocked startup began")
        let cancelled = expectation(description: "blocked startup cancelled")
        gate.onWait = { started.fulfill() }
        gate.onCancel = { cancelled.fulfill() }
        cloud.themesHandler = gate.wait
        var manager: TerminalThemeManager? = makeManager(
            defaults: defaults,
            cloud: cloud,
            queue: queue,
            isSyncEnabled: { true },
            startsSynchronization: true
        )
        weak var releasedManager: TerminalThemeManager?
        releasedManager = manager

        await fulfillment(of: [started], timeout: 1)
        manager = nil
        await fulfillment(of: [cancelled], timeout: 1)

        XCTAssertNil(releasedManager)
        XCTAssertEqual(queue.drainCount, 0)
        gate.resolve([])
    }

    func testBlockedDebounceDoesNotRetainOwnerAndObservesCancellation() async throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let queue = TerminalThemeMutationQueueSpy()
        let preferenceChanges = TerminalThemePreferenceChangeSourceStub()
        let debounce = TerminalThemeDebounceGate()
        let startupDrained = expectation(description: "startup drain")
        queue.onDrain = { startupDrained.fulfill() }
        var manager: TerminalThemeManager? = makeManager(
            defaults: defaults,
            queue: queue,
            preferenceChanges: preferenceChanges,
            isSyncEnabled: { true },
            waitForPreferenceSyncDebounce: debounce.wait,
            startsSynchronization: true
        )
        weak var releasedManager: TerminalThemeManager?
        releasedManager = manager
        await fulfillment(of: [startupDrained], timeout: 1)
        queue.reset()
        let started = expectation(description: "blocked debounce began")
        let cancelled = expectation(description: "blocked debounce cancelled")
        debounce.onWait = { started.fulfill() }
        debounce.onCancel = { cancelled.fulfill() }

        defaults.set("Aizen Light", forKey: persistenceKeys.darkTheme)
        preferenceChanges.publish()
        await fulfillment(of: [started], timeout: 1)
        manager = nil
        await fulfillment(of: [cancelled], timeout: 1)

        XCTAssertNil(releasedManager)
        debounce.releaseAll()
        await Task.yield()
        XCTAssertTrue(queue.enqueuedPreferences.isEmpty)
    }

    func testSyncDisabledRejectsBlockedStartupCompletionAndSkipsDrain() async throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cloud = TerminalThemeCloudStub()
        let queue = TerminalThemeMutationQueueSpy()
        let lifecycle = TerminalThemeSyncLifecycleStub()
        let gate = TerminalThemeCloudGate()
        let started = expectation(description: "blocked startup began")
        let cancelled = expectation(description: "blocked startup cancelled")
        gate.onWait = { started.fulfill() }
        gate.onCancel = { cancelled.fulfill() }
        cloud.themesHandler = gate.wait
        var syncEnabled = true
        let manager = makeManager(
            defaults: defaults,
            cloud: cloud,
            queue: queue,
            lifecycle: lifecycle,
            isSyncEnabled: { syncEnabled },
            startsSynchronization: true
        )
        let remote = TerminalTheme(
            name: "Late Remote",
            content: "background = #112233\nforeground = #ffffff\n",
            updatedAt: Date(timeIntervalSince1970: 2)
        )

        await fulfillment(of: [started], timeout: 1)
        syncEnabled = false
        lifecycle.publish(.syncDisabled)
        await fulfillment(of: [cancelled], timeout: 1)
        gate.resolve([remote])
        await Task.yield()

        XCTAssertTrue(manager.customThemes.isEmpty)
        XCTAssertEqual(queue.drainCount, 0)
    }

    func testDeinitRemovesInjectedLifecycleObserver() async throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let lifecycle = TerminalThemeSyncLifecycleStub()
        let preferenceChanges = TerminalThemePreferenceChangeSourceStub()
        let removed = expectation(description: "theme lifecycle observer removed")
        let preferenceRemoved = expectation(description: "theme preference observer removed")
        lifecycle.onRemove = { removed.fulfill() }
        preferenceChanges.onRemove = { preferenceRemoved.fulfill() }
        var manager: TerminalThemeManager? = makeManager(
            defaults: defaults,
            lifecycle: lifecycle,
            preferenceChanges: preferenceChanges,
            startsSynchronization: true
        )
        weak var releasedManager: TerminalThemeManager?
        releasedManager = manager

        manager = nil
        await fulfillment(of: [removed, preferenceRemoved], timeout: 1)

        XCTAssertNil(releasedManager)
        XCTAssertEqual(lifecycle.removedObserverIDs.count, 1)
        XCTAssertEqual(preferenceChanges.removeCount, 1)
    }

    func makeManager(
        defaults: UserDefaults,
        persistence: (any TerminalThemePersistence)? = nil,
        cloud: TerminalThemeCloudStub? = nil,
        queue: TerminalThemeMutationQueueSpy? = nil,
        lifecycle: TerminalThemeSyncLifecycleStub? = nil,
        preferenceChanges: TerminalThemePreferenceChangeSourceStub? = nil,
        themeFiles: (any TerminalThemeFileSynchronizing)? = nil,
        builtInThemeCatalog: (any BuiltInTerminalThemeCatalog)? = nil,
        paletteResolver: (any TerminalThemePaletteResolving)? = nil,
        isSyncEnabled: @escaping () -> Bool = { false },
        now: @escaping () -> Date = Date.init,
        waitForPreferenceSyncDebounce: @escaping () async throws -> Void = {},
        startsSynchronization: Bool = false
    ) -> TerminalThemeManager {
        let cloud = cloud ?? TerminalThemeCloudStub()
        let queue = queue ?? TerminalThemeMutationQueueSpy()
        let lifecycle = lifecycle ?? TerminalThemeSyncLifecycleStub()
        let preferenceChanges = preferenceChanges ?? TerminalThemePreferenceChangeSourceStub()
        let themeFiles = themeFiles ?? TerminalThemeFileStore(directoryURL: temporaryDirectory)
        let builtInThemeCatalog = builtInThemeCatalog ?? BuiltInTerminalThemeCatalogStub(
            names: ["Aizen Dark", "Aizen Light"]
        )
        let paletteResolver = paletteResolver ?? ThemeColorParserPaletteResolver()
        return TerminalThemeManager(
            dependencies: TerminalThemeManagerDependencies(
                persistence: persistence ?? UserDefaultsTerminalThemePersistence(
                    defaults: defaults,
                    keys: persistenceKeys
                ),
                cloud: cloud,
                mutationQueue: queue,
                syncLifecycle: lifecycle,
                preferenceChanges: preferenceChanges,
                themeFiles: themeFiles,
                builtInThemeCatalog: builtInThemeCatalog,
                paletteResolver: paletteResolver,
                isSyncEnabled: isSyncEnabled,
                now: now,
                waitForPreferenceSyncDebounce: waitForPreferenceSyncDebounce,
                startsSynchronization: startsSynchronization
            )
        )
    }
}
