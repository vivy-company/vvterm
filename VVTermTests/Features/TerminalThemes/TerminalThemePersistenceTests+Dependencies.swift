import Combine
import XCTest
@testable import VVTerm

extension TerminalThemePersistenceTests {
    func testInjectedThemePortsOwnFilesCatalogAndCustomPaletteResolution() throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let theme = TerminalTheme(
            name: "Port Theme",
            content: "background = #102030\nforeground = #A0B0C0\n"
        )
        defaults.set(try JSONEncoder().encode([theme]), forKey: persistenceKeys.customThemes)
        defaults.set(theme.name, forKey: persistenceKeys.darkTheme)
        defaults.set(false, forKey: persistenceKeys.usesPerAppearanceTheme)
        let themeFiles = TerminalThemeFilesSpy()
        let catalog = BuiltInTerminalThemeCatalogStub(
            names: ["Aizen Dark", "Aizen Light", "Reserved"]
        )
        let customPalette = TerminalThemePalette(
            backgroundHex: "#010203",
            foregroundHex: "#040506",
            cursorHex: "#070809",
            cursorTextHex: "#0A0B0C"
        )
        let paletteResolver = TerminalThemePaletteResolverSpy(
            contentPalette: customPalette
        )

        let manager = makeManager(
            defaults: defaults,
            themeFiles: themeFiles,
            builtInThemeCatalog: catalog,
            paletteResolver: paletteResolver
        )

        XCTAssertEqual(themeFiles.synchronizedThemes, [[theme]])
        XCTAssertEqual(paletteResolver.cacheInvalidationCount, 1)
        XCTAssertEqual(paletteResolver.resolvedContents, [theme.content])
        XCTAssertTrue(paletteResolver.resolvedNames.isEmpty)
        XCTAssertEqual(manager.activeAppearanceSnapshot.darkTheme.palette, customPalette)
        XCTAssertEqual(manager.suggestThemeName(from: "Reserved"), "Reserved 2")
    }

    func testInjectedPaletteResolverHandlesBuiltInTheme() throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("Catalog Theme", forKey: persistenceKeys.darkTheme)
        defaults.set(false, forKey: persistenceKeys.usesPerAppearanceTheme)
        let namedPalette = TerminalThemePalette(
            backgroundHex: "#111111",
            foregroundHex: "#222222",
            cursorHex: "#333333",
            cursorTextHex: "#444444"
        )
        let paletteResolver = TerminalThemePaletteResolverSpy(
            namedPalette: namedPalette
        )

        let manager = makeManager(
            defaults: defaults,
            builtInThemeCatalog: BuiltInTerminalThemeCatalogStub(
                names: ["Aizen Dark", "Aizen Light", "Catalog Theme"]
            ),
            paletteResolver: paletteResolver
        )

        XCTAssertEqual(paletteResolver.resolvedNames, ["Catalog Theme"])
        XCTAssertTrue(paletteResolver.resolvedContents.isEmpty)
        XCTAssertEqual(manager.activeAppearanceSnapshot.darkTheme.palette, namedPalette)
    }

    func testInjectedClockAndPersistenceAdapterOwnThemeMutation() throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let now = Date(timeIntervalSince1970: 1234)
        let manager = makeManager(defaults: defaults, now: { now })

        let theme = try manager.createCustomTheme(
            name: "Clocked",
            content: "background = #010203\nforeground = #FFFFFF\n"
        )

        XCTAssertEqual(theme.updatedAt, now)
        XCTAssertNotNil(defaults.data(forKey: persistenceKeys.customThemes))
    }

    func testInjectedPersistencePortOwnsThemeLoadAndSave() throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let existingTheme = TerminalTheme(
            name: "Existing",
            content: "background = #010203\nforeground = #FFFFFF\n"
        )
        let persistence = TerminalThemePersistenceSpy(themes: [existingTheme])
        let manager = makeManager(
            defaults: defaults,
            persistence: persistence,
            themeFiles: TerminalThemeFilesSpy(),
            paletteResolver: TerminalThemePaletteResolverSpy()
        )

        XCTAssertEqual(manager.customThemes, [existingTheme])

        let createdTheme = try manager.createCustomTheme(
            name: "Created",
            content: "background = #112233\nforeground = #FFFFFF\n"
        )

        XCTAssertEqual(
            persistence.savedThemeSnapshots.last,
            [existingTheme, createdTheme]
        )
        XCTAssertEqual(persistence.cachedBackgroundHexes.last, "#101418")
    }

    func testRenamedThemeMigratesBothSelectionsThroughPersistencePort() throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let themeID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let existingTheme = TerminalTheme(
            id: themeID,
            name: "Old Name",
            content: "background = #010203\nforeground = #FFFFFF\n"
        )
        let persistence = TerminalThemePersistenceSpy(
            themes: [existingTheme],
            selection: TerminalThemeSelection(
                darkThemeName: existingTheme.name,
                lightThemeName: existingTheme.name,
                usePerAppearanceTheme: true
            )
        )
        let manager = makeManager(
            defaults: defaults,
            persistence: persistence,
            themeFiles: TerminalThemeFilesSpy()
        )

        _ = try manager.updateCustomTheme(
            id: themeID,
            name: "New Name",
            content: existingTheme.content
        )

        XCTAssertEqual(
            persistence.selection,
            TerminalThemeSelection(
                darkThemeName: "New Name",
                lightThemeName: "New Name",
                usePerAppearanceTheme: true
            )
        )
        XCTAssertEqual(manager.themeSelection, persistence.selection)
    }

    func testUISelectionUpdatePersistsPublishesAndActivatesExactlyOnce() throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let persistence = TerminalThemePersistenceSpy()
        let manager = makeManager(defaults: defaults, persistence: persistence)
        var publishedSelections: [TerminalThemeSelection] = []
        let observation = manager.$themeSelection.dropFirst().sink {
            publishedSelections.append($0)
        }
        defer { observation.cancel() }
        let initialSelectionWriteCount = persistence.savedSelections.count
        let initialCacheWriteCount = persistence.cachedBackgroundHexes.count
        let expected = TerminalThemeSelection(
            darkThemeName: "Aizen Light",
            lightThemeName: "Aizen Light",
            usePerAppearanceTheme: true
        )

        manager.selectTheme(named: "Aizen Light", for: .both)

        XCTAssertEqual(manager.themeSelection, expected)
        XCTAssertEqual(persistence.selection, expected)
        XCTAssertEqual(
            persistence.savedSelections.count,
            initialSelectionWriteCount + 1
        )
        XCTAssertEqual(publishedSelections, [expected])
        XCTAssertEqual(
            persistence.cachedBackgroundHexes.count,
            initialCacheWriteCount + 1
        )
    }

    func testSelectionUpdatesAreIdempotent() throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let persistence = TerminalThemePersistenceSpy()
        let manager = makeManager(defaults: defaults, persistence: persistence)
        var publishedSelectionCount = 0
        let observation = manager.$themeSelection.dropFirst().sink { _ in
            publishedSelectionCount += 1
        }
        defer { observation.cancel() }
        let initialSelectionWriteCount = persistence.savedSelections.count
        let initialCacheWriteCount = persistence.cachedBackgroundHexes.count

        manager.selectTheme(named: "Aizen Dark", for: .dark)
        manager.selectTheme(named: "Aizen Light", for: .light)
        manager.setUsesPerAppearanceTheme(true)

        XCTAssertEqual(persistence.savedSelections.count, initialSelectionWriteCount)
        XCTAssertEqual(publishedSelectionCount, 0)
        XCTAssertEqual(
            persistence.cachedBackgroundHexes.count,
            initialCacheWriteCount
        )
    }

    func testInvalidUISelectionIsNormalizedByTheManager() throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let persistence = TerminalThemePersistenceSpy(
            selection: TerminalThemeSelection(
                darkThemeName: "Aizen Light",
                lightThemeName: "Aizen Dark",
                usePerAppearanceTheme: true
            )
        )
        let manager = makeManager(defaults: defaults, persistence: persistence)
        let initialSelectionWriteCount = persistence.savedSelections.count
        let expected = TerminalThemeSelection(
            darkThemeName: "Aizen Dark",
            lightThemeName: "Aizen Light",
            usePerAppearanceTheme: true
        )

        manager.selectTheme(named: "../Missing Theme", for: .both)

        XCTAssertEqual(manager.themeSelection, expected)
        XCTAssertEqual(persistence.selection, expected)
        XCTAssertEqual(
            persistence.savedSelections.count,
            initialSelectionWriteCount + 1
        )
    }

    func testForegroundAndSyncEnabledUseInjectedStateAndFeatureMergePolicy() async throws {
        let suiteName = "TerminalThemePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let themeID = UUID()
        let local = TerminalTheme(
            id: themeID,
            name: "Local",
            content: "background = #000000\nforeground = #ffffff\n",
            updatedAt: Date(timeIntervalSince1970: 1)
        )
        defaults.set(try JSONEncoder().encode([local]), forKey: persistenceKeys.customThemes)
        let remote = TerminalTheme(
            id: themeID,
            name: "Remote",
            content: "background = #112233\nforeground = #ffffff\n",
            updatedAt: Date(timeIntervalSince1970: 2)
        )
        let cloud = TerminalThemeCloudStub()
        cloud.themes = [remote]
        cloud.preference = TerminalThemePreference(
            darkThemeName: "Aizen Dark",
            lightThemeName: "Aizen Light",
            usePerAppearanceTheme: true,
            updatedAt: .distantPast
        )
        let queue = TerminalThemeMutationQueueSpy()
        let lifecycle = TerminalThemeSyncLifecycleStub()
        var syncEnabled = false
        let manager = makeManager(
            defaults: defaults,
            cloud: cloud,
            queue: queue,
            lifecycle: lifecycle,
            isSyncEnabled: { syncEnabled },
            startsSynchronization: true
        )
        lifecycle.publish(.foreground)
        XCTAssertEqual(cloud.themeFetchCount, 0)
        XCTAssertEqual(manager.customThemes, [local])

        let synced = expectation(description: "enabled theme sync")
        let enabledDrained = expectation(description: "enabled theme drain")
        cloud.onThemeFetch = { synced.fulfill() }
        queue.onDrain = { enabledDrained.fulfill() }
        syncEnabled = true
        lifecycle.publish(.syncEnabled)
        await fulfillment(of: [synced, enabledDrained], timeout: 1)

        XCTAssertEqual(manager.customThemes, [remote])
        XCTAssertEqual(queue.drainCount, 1)
    }
}
