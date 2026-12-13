import Combine
import XCTest
@testable import VVTerm

@MainActor
final class TerminalThemePersistenceTests: XCTestCase {
    var temporaryDirectory: URL!
    let persistenceKeys = TerminalThemeUserDefaultsKeys(
        customThemes: "test.terminal-themes",
        darkTheme: "test.terminal-theme.dark",
        lightTheme: "test.terminal-theme.light",
        usesPerAppearanceTheme: "test.terminal-theme.per-appearance",
        preferenceUpdatedAt: "test.terminal-theme.updated-at",
        activeBackgroundCache: "test.terminal-theme.background"
    )

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VVTermThemeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
        temporaryDirectory = nil
    }

    func testDuplicatePreservesContentAndSelectionAndQueuesFreshCloudRecords() async throws {
        let suite = "TerminalThemeDuplicateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = TerminalThemeMutationQueueSpy()
        let manager = makeManager(defaults: defaults, queue: queue, isSyncEnabled: { true })
        let selection = manager.themeSelection
        let queued = expectation(description: "Original and two copies queued")
        queue.onDrain = {
            if queue.enqueuedThemes.count == 3 { queued.fulfill() }
        }
        let source = try manager.createCustomTheme(
            name: "Original",
            content: "background=#123456\nforeground=#abcdef\npalette=0=#010203\n# retained comment\n"
        )
        let copy = try manager.duplicateCustomTheme(id: source.id)
        let secondCopy = try manager.duplicateCustomTheme(id: source.id)
        XCTAssertEqual(copy.name, "Original 2")
        XCTAssertEqual(secondCopy.name, "Original 3")
        XCTAssertEqual(Set([source.id, copy.id, secondCopy.id]).count, 3)
        XCTAssertEqual(copy.content, source.content)
        XCTAssertEqual(secondCopy.content, source.content)
        XCTAssertEqual(manager.customThemes.first { $0.id == source.id }, source)
        XCTAssertEqual(manager.themeSelection, selection)
        XCTAssertNil(copy.deletedAt)
        await fulfillment(of: [queued], timeout: 3)
        XCTAssertEqual(queue.enqueuedThemes, [source, copy, secondCopy])
        let reloaded = makeManager(defaults: defaults)
        XCTAssertEqual(reloaded.customThemes, manager.customThemes)
    }

    func testDuplicateRejectsMissingDeletedAndInvalidSources() throws {
        let suite = "TerminalThemeDuplicateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let broken = TerminalTheme(name: "Broken", content: "not a theme")
        let deleted = TerminalTheme(name: "Deleted", content: "background = #123456\nforeground = #abcdef", deletedAt: Date())
        let persistence = TerminalThemePersistenceSpy(themes: [broken, deleted])
        let manager = makeManager(defaults: defaults, persistence: persistence)
        let original = manager.customThemes
        XCTAssertThrowsError(try manager.duplicateCustomTheme(id: broken.id))
        XCTAssertEqual(manager.customThemes, original)
        for id in [deleted.id, UUID()] {
            XCTAssertThrowsError(try manager.duplicateCustomTheme(id: id)) { error in
                guard case .themeNotFound? = error as? TerminalThemeValidationError else {
                    return XCTFail("Expected a missing or deleted source to be rejected before content validation")
                }
            }
            XCTAssertEqual(manager.customThemes, original)
        }
    }

    func testDuplicateKeepsNamesWithinExistingLengthLimit() throws {
        let suite = "TerminalThemeDuplicateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = makeManager(defaults: defaults)
        let source = try manager.createCustomTheme(name: String(repeating: "a", count: 80), content: "background = #123456\nforeground = #abcdef")
        let copy = try manager.duplicateCustomTheme(id: source.id)
        XCTAssertEqual(copy.name.count, 80)
        XCTAssertTrue(copy.name.hasSuffix(" 2"))
        XCTAssertEqual(copy.content, source.content)
    }

    func testLiveDependenciesRouteInjectedOwnersAndFacts() throws {
        let suiteName = "TerminalThemeLiveDependenciesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let notificationCenter = NotificationCenter()
        let cloud = TerminalThemeCloudStub()
        let queue = TerminalThemeMutationQueueSpy()
        let lifecycle = TerminalThemeSyncLifecycleStub()
        let themeFiles = TerminalThemeFilesSpy()
        let catalog = BuiltInTerminalThemeCatalogStub(names: ["Injected Theme"])
        let paletteResolver = TerminalThemePaletteResolverSpy()
        let now = Date(timeIntervalSince1970: 123)
        var syncEnabled = true
        let dependencies = TerminalThemeManagerDependencies.live(
            defaults: defaults,
            notificationCenter: notificationCenter,
            cloud: cloud,
            mutationQueue: queue,
            syncLifecycle: lifecycle,
            themeFiles: themeFiles,
            builtInThemeCatalog: catalog,
            paletteResolver: paletteResolver,
            isSyncEnabled: { syncEnabled },
            now: { now }
        )

        XCTAssertTrue(dependencies.cloud === cloud)
        XCTAssertTrue(dependencies.mutationQueue === queue)
        XCTAssertTrue(dependencies.syncLifecycle === lifecycle)
        XCTAssertTrue((dependencies.themeFiles as? TerminalThemeFilesSpy) === themeFiles)
        XCTAssertTrue(
            (dependencies.paletteResolver as? TerminalThemePaletteResolverSpy)
                === paletteResolver
        )
        XCTAssertEqual(dependencies.builtInThemeCatalog.themeNames(), ["Injected Theme"])
        XCTAssertTrue(dependencies.isSyncEnabled())
        syncEnabled = false
        XCTAssertFalse(dependencies.isSyncEnabled())
        XCTAssertEqual(dependencies.now(), now)
        XCTAssertTrue(dependencies.startsSynchronization)

        let selection = TerminalThemeSelection(
            darkThemeName: "Injected Dark",
            lightThemeName: "Injected Light",
            usePerAppearanceTheme: true
        )
        dependencies.persistence.saveSelection(selection)
        XCTAssertEqual(
            defaults.string(forKey: TerminalThemeUserDefaultsKeys.live.darkTheme),
            selection.darkThemeName
        )
        XCTAssertEqual(
            defaults.string(forKey: TerminalThemeUserDefaultsKeys.live.lightTheme),
            selection.lightThemeName
        )

        var notificationCount = 0
        let observer = dependencies.preferenceChanges.observeChanges {
            notificationCount += 1
        }
        notificationCenter.post(
            name: UserDefaults.didChangeNotification,
            object: defaults
        )
        XCTAssertEqual(notificationCount, 1)
        dependencies.preferenceChanges.removeObserver(observer)
    }

    func testInvalidThemeSurvivesLoadingAndDoesNotDeleteItsFileOrSelection() throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let original = "background = #000000\nforeground = #ffffff\ncommand = whoami\n"
        let theme = TerminalTheme(name: "Legacy Theme", content: original)
        defaults.set(
            try JSONEncoder().encode([theme]),
            forKey: persistenceKeys.customThemes
        )
        defaults.set(theme.name, forKey: persistenceKeys.darkTheme)

        let store = TerminalThemeFileStore(directoryURL: temporaryDirectory)
        let fileURL = try XCTUnwrap(store.fileURL(for: theme.name))
        try original.write(to: fileURL, atomically: true, encoding: .utf8)

        let manager = makeManager(defaults: defaults, themeFiles: store)

        XCTAssertEqual(manager.customThemes, [theme])
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), original)
        XCTAssertEqual(
            defaults.string(forKey: persistenceKeys.darkTheme),
            theme.name
        )
        XCTAssertEqual(
            manager.applicationThemeName(preferred: theme.name, fallback: "Aizen Dark"),
            "Aizen Dark"
        )
        XCTAssertEqual(
            manager.appearanceSnapshot(for: .dark).activeTheme.name,
            "Aizen Dark"
        )
    }

    func testMalformedPersistedThemesLoadAsEmptyWithoutReplacingTheStoredData() throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let malformedData = Data("not-json".utf8)
        defaults.set(malformedData, forKey: persistenceKeys.customThemes)

        let manager = makeManager(defaults: defaults)

        XCTAssertTrue(manager.customThemes.isEmpty)
        XCTAssertEqual(defaults.data(forKey: persistenceKeys.customThemes), malformedData)
    }

    func testValidThemeWriteDoesNotDeleteUnrelatedThemeFiles() throws {
        let store = TerminalThemeFileStore(directoryURL: temporaryDirectory)
        let unrelatedURL = temporaryDirectory.appendingPathComponent("Existing Legacy Theme")
        let original = "legacy content"
        try original.write(to: unrelatedURL, atomically: true, encoding: .utf8)

        let validTheme = TerminalTheme(
            name: "Valid Theme",
            content: "background = #000000\nforeground = #ffffff\n"
        )
        try store.synchronize([validTheme])

        XCTAssertEqual(try String(contentsOf: unrelatedURL, encoding: .utf8), original)
        let validURL = try XCTUnwrap(store.fileURL(for: validTheme.name))
        XCTAssertTrue(FileManager.default.fileExists(atPath: validURL.path))
    }

    func testFailedValidationDoesNotReplaceExistingThemeFile() throws {
        let store = TerminalThemeFileStore(directoryURL: temporaryDirectory)
        let theme = TerminalTheme(
            name: "Needs Repair",
            content: "background = #000000\nforeground = #ffffff\ncommand = whoami\n"
        )
        let fileURL = try XCTUnwrap(store.fileURL(for: theme.name))
        let existing = "background = #112233\nforeground = #ddeeff\n"
        try existing.write(to: fileURL, atomically: true, encoding: .utf8)

        try store.synchronize([theme])

        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), existing)
    }

    func testInvalidRemoteThemeDoesNotReplaceValidLocalTheme() {
        let id = UUID()
        let local = TerminalTheme(
            id: id,
            name: "Safe Theme",
            content: "background = #000000\nforeground = #ffffff\n",
            updatedAt: Date(timeIntervalSince1970: 1)
        )
        let invalidRemote = TerminalTheme(
            id: id,
            name: "Safe Theme",
            content: "background = #000000\nforeground = #ffffff\ncommand = whoami\n",
            updatedAt: Date(timeIntervalSince1970: 2)
        )

        XCTAssertEqual(TerminalThemeMergePolicy.merge(local: [local], remote: [invalidRemote]), [local])
    }

    func testExplicitDeletionRemovesThemeFile() throws {
        let store = TerminalThemeFileStore(directoryURL: temporaryDirectory)
        var theme = TerminalTheme(
            name: "Delete Me",
            content: "background = #000000\nforeground = #ffffff\n"
        )
        try store.synchronize([theme])
        let fileURL = try XCTUnwrap(store.fileURL(for: theme.name))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        theme.deletedAt = Date()
        try store.synchronize([theme])

        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testAppearanceSnapshotResolvesBothThemesFromOnePreferenceSnapshot() throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let darkTheme = TerminalTheme(
            name: "Test Dark",
            content: "background = #102030\nforeground = #A0B0C0\ncursor-color = #D0E0F0\n"
        )
        let lightTheme = TerminalTheme(
            name: "Test Light",
            content: "background = #F1F2F3\nforeground = #112233\ncursor-text = #445566\n"
        )
        defaults.set(
            try JSONEncoder().encode([darkTheme, lightTheme]),
            forKey: persistenceKeys.customThemes
        )
        defaults.set(darkTheme.name, forKey: persistenceKeys.darkTheme)
        defaults.set(lightTheme.name, forKey: persistenceKeys.lightTheme)
        defaults.set(true, forKey: persistenceKeys.usesPerAppearanceTheme)

        let manager = makeManager(defaults: defaults)
        let snapshot = manager.appearanceSnapshot(for: .light)

        XCTAssertEqual(snapshot.activeTheme.name, lightTheme.name)
        XCTAssertEqual(snapshot.lightTheme.palette.backgroundHex, "#F1F2F3")
        XCTAssertEqual(snapshot.lightTheme.palette.foregroundHex, "#112233")
        XCTAssertEqual(snapshot.lightTheme.palette.cursorHex, "#112233")
        XCTAssertEqual(snapshot.lightTheme.palette.cursorTextHex, "#445566")
        XCTAssertEqual(snapshot.darkTheme.palette.backgroundHex, "#102030")
        XCTAssertEqual(snapshot.darkTheme.palette.foregroundHex, "#A0B0C0")
        XCTAssertEqual(snapshot.darkTheme.palette.cursorHex, "#D0E0F0")
        XCTAssertEqual(snapshot.darkTheme.palette.cursorTextHex, "#102030")
    }

    func testAppearanceActivationIsOrderedAndOwnsLegacyBackgroundCache() throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let darkTheme = TerminalTheme(
            name: "Ordered Dark",
            content: "background = #010203\nforeground = #FFFFFF\n"
        )
        let lightTheme = TerminalTheme(
            name: "Ordered Light",
            content: "background = #FDFCFB\nforeground = #000000\n"
        )
        defaults.set(
            try JSONEncoder().encode([darkTheme, lightTheme]),
            forKey: persistenceKeys.customThemes
        )
        defaults.set(darkTheme.name, forKey: persistenceKeys.darkTheme)
        defaults.set(lightTheme.name, forKey: persistenceKeys.lightTheme)
        defaults.set(true, forKey: persistenceKeys.usesPerAppearanceTheme)

        let manager = makeManager(defaults: defaults)

        let lightSnapshot = manager.activateAppearance(.light)
        XCTAssertEqual(manager.activeAppearanceSnapshot, lightSnapshot)
        XCTAssertEqual(defaults.string(forKey: persistenceKeys.activeBackgroundCache), "#FDFCFB")

        let darkSnapshot = manager.activateAppearance(.dark)
        XCTAssertEqual(manager.activeAppearanceSnapshot, darkSnapshot)
        XCTAssertEqual(defaults.string(forKey: persistenceKeys.activeBackgroundCache), "#010203")
    }
}
