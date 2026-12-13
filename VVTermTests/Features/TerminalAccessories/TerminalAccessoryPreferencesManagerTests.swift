import XCTest
@testable import VVTerm

@MainActor
final class TerminalAccessoryCloudStub: TerminalAccessoryCloudClient {
    var result: TerminalAccessoryProfile?
    private(set) var syncCallCount = 0
    var onSync: (() -> Void)?
    var syncHandler: ((TerminalAccessoryProfile) async throws -> TerminalAccessoryProfile)?

    func syncTerminalAccessoryProfile(
        _ localProfile: TerminalAccessoryProfile
    ) async throws -> TerminalAccessoryProfile {
        syncCallCount += 1
        onSync?()
        if let syncHandler {
            return try await syncHandler(localProfile)
        }
        return result ?? localProfile
    }
}

@MainActor
final class TerminalAccessoryMutationQueueSpy: TerminalAccessoryMutationQueue {
    private(set) var enqueuedProfiles: [TerminalAccessoryProfile] = []
    private(set) var drainCount = 0
    var onEnqueue: (() -> Void)?
    var onDrain: (() -> Void)?
    var enqueueError: Error?

    func enqueueTerminalAccessoryProfileUpsert(_ profile: TerminalAccessoryProfile) throws {
        onEnqueue?()
        if let enqueueError { throw enqueueError }
        enqueuedProfiles.append(profile)
    }

    func drainPendingMutations() async {
        drainCount += 1
        onDrain?()
    }
}

enum TerminalAccessoryMutationQueueTestError: Error {
    case rejected
}

@MainActor
final class TerminalAccessorySyncLifecycleStub: TerminalAccessorySyncLifecycle {
    private var observers: [UUID: (CloudKitSyncLifecycleEvent) -> Void] = [:]
    private(set) var removedObserverIDs: [UUID] = []
    var onRemove: (() -> Void)?

    func observe(
        _ observer: @escaping (CloudKitSyncLifecycleEvent) -> Void
    ) -> UUID {
        let id = UUID()
        observers[id] = observer
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
        removedObserverIDs.append(id)
        onRemove?()
    }

    func publish(_ event: CloudKitSyncLifecycleEvent) {
        for observer in observers.values {
            observer(event)
        }
    }
}

@MainActor
final class TerminalAccessoryDebounceGate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    var onWait: (() -> Void)?
    var onCancel: (() -> Void)?

    func wait() async throws {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                continuations.append(continuation)
                onWait?()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.onCancel?()
            }
        }
    }

    func releaseAll() {
        let pending = continuations
        continuations.removeAll()
        pending.forEach { $0.resume() }
    }
}

@MainActor
final class TerminalAccessoryCloudGate {
    private var continuation: CheckedContinuation<TerminalAccessoryProfile, Never>?
    var onWait: (() -> Void)?
    var onCancel: (() -> Void)?

    func wait(
        localProfile: TerminalAccessoryProfile
    ) async throws -> TerminalAccessoryProfile {
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                onWait?()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.onCancel?()
            }
        }
    }

    func resolve(_ profile: TerminalAccessoryProfile) {
        continuation?.resume(returning: profile)
        continuation = nil
    }
}

@MainActor
final class TerminalAccessoryResolutionSourceStub: TerminalAccessoryResolutionSource {
    private var observers: [UUID: (TerminalAccessoryProfile) -> Void] = [:]
    private(set) var removedObserverIDs: [UUID] = []
    var onRemove: (() -> Void)?

    func observeTerminalAccessoryProfile(
        _ observer: @escaping (TerminalAccessoryProfile) -> Void
    ) -> UUID {
        let id = UUID()
        observers[id] = observer
        return id
    }

    func removeTerminalAccessoryProfileObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
        removedObserverIDs.append(id)
        onRemove?()
    }

    func publish(_ profile: TerminalAccessoryProfile) {
        for observer in observers.values {
            observer(profile)
        }
    }
}

@MainActor
private final class TerminalAccessoryProfileStoreSpy: TerminalAccessoryProfilePersisting {
    private let initialProfile: TerminalAccessoryProfile
    private(set) var savedProfiles: [TerminalAccessoryProfile] = []

    init(initialProfile: TerminalAccessoryProfile) {
        self.initialProfile = initialProfile
    }

    func loadProfile(defaultWriterID: String) -> TerminalAccessoryProfile {
        initialProfile
    }

    func saveProfile(_ profile: TerminalAccessoryProfile) {
        savedProfiles.append(profile)
    }
}

@MainActor
final class TerminalAccessoryPreferencesManagerTests: XCTestCase {
    private var defaultsSuiteName: String!
    var defaults: UserDefaults!
    let persistenceKey = "test.terminal-accessory-profile"
    let writerID = "test-writer"

    override func setUp() {
        super.setUp()
        defaultsSuiteName = "TerminalAccessoryPreferencesManagerTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)
        defaults.removePersistentDomain(forName: defaultsSuiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        defaults = nil
        defaultsSuiteName = nil
        super.tearDown()
    }

    func testLiveDependenciesRouteInjectedOwnersAndFacts() {
        let cloud = TerminalAccessoryCloudStub()
        let queue = TerminalAccessoryMutationQueueSpy()
        let lifecycle = TerminalAccessorySyncLifecycleStub()
        let resolutionSource = TerminalAccessoryResolutionSourceStub()
        let now = Date(timeIntervalSince1970: 123)
        let actionID = UUID()
        var syncEnabled = true
        let dependencies = TerminalAccessoryPreferencesDependencies.live(
            defaults: defaults,
            cloud: cloud,
            mutationQueue: queue,
            syncLifecycle: lifecycle,
            resolutionSource: resolutionSource,
            writerID: writerID,
            isSyncEnabled: { syncEnabled },
            now: { now },
            makeID: { actionID }
        )

        XCTAssertTrue(dependencies.cloud === cloud)
        XCTAssertTrue(dependencies.mutationQueue === queue)
        XCTAssertTrue(dependencies.syncLifecycle === lifecycle)
        XCTAssertTrue(dependencies.resolutionSource === resolutionSource)
        XCTAssertEqual(dependencies.writerID, writerID)
        XCTAssertTrue(dependencies.isSyncEnabled())
        syncEnabled = false
        XCTAssertFalse(dependencies.isSyncEnabled())
        XCTAssertEqual(dependencies.now(), now)
        XCTAssertEqual(dependencies.makeID(), actionID)
        XCTAssertTrue(dependencies.startsSynchronization)

        XCTAssertEqual(
            dependencies.profileStore.loadProfile(
                defaultWriterID: writerID
            ).lastWriterDeviceId,
            writerID
        )
        XCTAssertNotNil(
            defaults.data(
                forKey: UserDefaultsTerminalAccessoryProfileStore.storageKey
            )
        )
    }

    func testCreateCustomActionPersistsAndUpdatesProfileMetadata() throws {
        let now = Date(timeIntervalSince1970: 1234)
        let actionID = UUID()
        let manager = makeManager(
            now: { now },
            makeID: { actionID }
        )

        let action = try manager.createCustomAction(
            title: "List Files",
            kind: .command,
            commandContent: "ls -la",
            commandSendMode: .insertAndEnter,
            shortcutKey: .l,
            shortcutModifiers: .init(control: true),
            hasProAccess: false
        )

        XCTAssertEqual(manager.customActions.map(\.id), [action.id])
        XCTAssertEqual(action.id, actionID)
        XCTAssertEqual(action.updatedAt, now)
        XCTAssertEqual(manager.profile.lastWriterDeviceId, writerID)
        XCTAssertEqual(manager.profile.customActions.first?.commandContent, "ls -la")
        XCTAssertNotNil(defaults.data(forKey: persistenceKey))
    }

    func testManagerLoadsAndSavesOnlyThroughInjectedProfileStore() {
        let initialProfile = TerminalAccessoryProfile.defaultValue(
            lastWriterDeviceId: writerID
        )
        let profileStore = TerminalAccessoryProfileStoreSpy(
            initialProfile: initialProfile
        )
        let manager = makeManager(profileStore: profileStore)

        XCTAssertEqual(manager.profile, initialProfile)

        manager.removeActiveItem(.system(.escape))

        XCTAssertEqual(profileStore.savedProfiles, [manager.profile])
    }

    func testResetToDefaultLayoutRestoresActiveItems() {
        let manager = makeManager()
        manager.removeActiveItem(.system(.escape))

        XCTAssertNotEqual(manager.activeItems, TerminalAccessoryProfile.defaultActiveItems)

        manager.resetToDefaultLayout()

        XCTAssertEqual(manager.activeItems, TerminalAccessoryProfile.defaultActiveItems)
        XCTAssertEqual(manager.profile.lastWriterDeviceId, writerID)
    }

    func testExplicitProAccessFactControlsCustomActionGate() throws {
        let manager = makeManager()

        for index in 0..<FreeTierLimits.maxCustomActions {
            _ = try manager.createCustomAction(
                title: "Action \(index)",
                kind: .command,
                commandContent: "echo \(index)",
                commandSendMode: .insertAndEnter,
                shortcutKey: .a,
                shortcutModifiers: .init(),
                hasProAccess: true
            )
        }

        XCTAssertTrue(manager.isCustomActionCreationProGated(hasProAccess: false))
        XCTAssertFalse(manager.isCustomActionCreationProGated(hasProAccess: true))
        XCTAssertEqual(
            manager.customActionLimit(hasProAccess: false),
            FreeTierLimits.maxCustomActions
        )
        XCTAssertEqual(
            manager.customActionLimit(hasProAccess: true),
            TerminalAccessoryProfile.maxCustomActions
        )
    }
}
