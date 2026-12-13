#if os(macOS)
import XCTest

@MainActor
final class ServerSidebarUITests: XCTestCase {
    func testFilterReleasesFocusAndKeepsTheQueryWhenClickingAway() throws {
        let (app, id) = try launchSidebar()
        defer { app.terminate() }
        let icon = app.buttons["vvterm.sidebar.environments"]
        let field = app.textFields["vvterm.sidebar.filterField"]
        let server = app.buttons["vvterm.sessions.server.\(id)"]
        let sidebar = icon.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 0, dy: -300))
        let detail = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.72))

        for outside in [sidebar, detail] {
            icon.click()
            XCTAssertTrue(field.waitForExistence(timeout: 3))
            field.click()
            field.typeText("missing")
            outside.click()
            XCTAssertTrue(field.waitForNonExistence(timeout: 3))
            XCTAssertTrue(app.staticTexts["No servers found."].exists)
            icon.click()
            XCTAssertTrue(field.waitForExistence(timeout: 3))
            XCTAssertEqual(field.value as? String, "missing")
            field.click()
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(field.waitForNonExistence(timeout: 3))
            XCTAssertTrue(server.exists)
        }
    }

    func testWorkspaceSwitcherSharesTheFooterWithFilter() throws {
        let (app, id) = try launchSidebar()
        defer { app.terminate() }
        let switcher = app.buttons["vvterm.sidebar.workspace"]
        let filter = app.buttons["vvterm.sidebar.environments"]
        let addServer = app.buttons["vvterm.sidebar.addServer"]
        addServer.hover()
        XCTAssertEqual(switcher.frame.midY, addServer.frame.midY, accuracy: 1)
        XCTAssertLessThan(switcher.frame.maxX, filter.frame.midX)
        let workspaceFrame = switcher.frame
        let filterFrame = filter.frame
        let split = app.splitGroups.containing(.button, identifier: "vvterm.sidebar.workspace").firstMatch
        let window = app.windows.firstMatch
        let toolbar = window.toolbars.firstMatch
        XCTAssertTrue(toolbar.exists)
        XCTAssertGreaterThanOrEqual(app.buttons["vvterm.sessions.server.\(id)"].frame.minY + 1, toolbar.frame.maxY)
        let leadingInset = workspaceFrame.minX - split.frame.minX
        XCTAssertEqual(split.splitters.firstMatch.frame.midX - addServer.frame.maxX, leadingInset, accuracy: 2)
        XCTAssertEqual(window.frame.maxY - workspaceFrame.maxY, 10, accuracy: 1)
        filter.hover()
        XCTAssertEqual(switcher.frame, workspaceFrame)
        XCTAssertEqual(filter.frame, filterFrame)
        XCTAssertFalse(app.textFields["vvterm.sidebar.filterField"].exists)
        XCTAssertFalse(app.buttons["Settings"].exists)

        switcher.click()
        let choices = app.popovers.firstMatch
        let current = choices.buttons["Sidebar"]
        XCTAssertTrue(current.waitForExistence(timeout: 3))
        XCTAssertEqual(current.value as? String, "1 server")
        let edit = choices.buttons["Edit Workspace"]
        XCTAssertGreaterThanOrEqual(edit.frame.width, 28)
        edit.click()
        let name = app.textFields["Workspace name"]
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        XCTAssertEqual(name.value as? String, "Sidebar")
        app.buttons["Cancel"].click()

        switcher.click()
        current.click()
        XCTAssertTrue(choices.waitForNonExistence(timeout: 3))

        switcher.click()
        choices.buttons["New Workspace"].click()
        XCTAssertTrue(app.textFields["Workspace name"].waitForExistence(timeout: 3))
        app.buttons["Cancel"].click()
    }

    func testSidebarAndShortcutsSwitchBetweenFilesAndActivityMonitor() throws {
        let (app, id) = try launchSidebar(withFileTab: true)
        defer { app.terminate() }
        let tabs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "vvterm.sessions.tab."))
        let files = tabs.element(boundBy: 0)
        let stats = tabs.element(boundBy: 1)
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        files.click()
        app.buttons["vvterm.sessions.server.\(id)"].hover()
        let openStats = app.buttons["vvterm.sessions.openStats.\(id)"]
        XCTAssertTrue(openStats.waitForExistence(timeout: 3))
        openStats.click()
        XCTAssertTrue(stats.waitForExistence(timeout: 3))
        func expectSelection(_ tab: XCUIElement) {
            let selected = NSPredicate(format: "selected == true")
            let expectation = XCTNSPredicateExpectation(predicate: selected, object: tab)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 3), .completed)
        }
        expectSelection(stats)
        files.click()
        expectSelection(files)

        // Move between adjacent tabs without first leaving the group.
        let close = app.buttons["Close Tab"]
        for row in [stats, files, stats] {
            row.hover()
            let overRow = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in
                    close.exists && close.isHittable && abs(close.frame.midY - row.frame.midY) < 1
                },
                object: app
            )
            XCTAssertEqual(XCTWaiter.wait(for: [overRow], timeout: 3), .completed)
            XCTAssertTrue(files.isSelected)
        }
        app.typeKey("2", modifierFlags: .command)
        expectSelection(stats)
        app.typeKey("1", modifierFlags: .command)
        expectSelection(files)
        XCTAssertEqual(tabs.count, 2)
        closeActivityMonitor(stats, in: app)
        XCTAssertTrue(files.isSelected)
        XCTAssertEqual(tabs.count, 1)
    }

    func testActivityMonitorAloneShowsCloseOnHoverAndCloses() throws {
        let (app, server) = try launchSidebar()
        defer { app.terminate() }
        app.buttons["vvterm.sessions.server.\(server)"].hover()
        let open = app.buttons["vvterm.sessions.openStats.\(server)"]
        XCTAssertTrue(open.waitForExistence(timeout: 3))
        open.click()
        let stats = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "vvterm.sessions.tab.")).firstMatch
        XCTAssertTrue(stats.waitForExistence(timeout: 3))
        closeActivityMonitor(stats, in: app)
        XCTAssertTrue(app.buttons["vvterm.serverList.connect.\(server)"].waitForExistence(timeout: 3))
    }

    private func closeActivityMonitor(_ row: XCUIElement, in app: XCUIApplication) {
        let close = app.buttons["Close Tab"]
        app.buttons["vvterm.sidebar.addServer"].hover()
        XCTAssertTrue(close.waitForNonExistence(timeout: 3))
        row.hover()
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        XCTAssertEqual(close.frame.midY, row.frame.midY, accuracy: 1)
        close.hover()
        XCTAssertTrue(close.isHittable)
        close.click()
        let confirm = app.buttons["vvterm.sessions.confirmRemoval"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.click()
        XCTAssertTrue(row.waitForNonExistence(timeout: 3))
    }

    func testFileTabMenuUsesSidebarDirections() throws {
        let (app, _) = try launchSidebar(withFileTab: true)
        defer { app.terminate() }
        let tab = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "vvterm.sessions.tab.")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        tab.rightClick()
        XCTAssertTrue(app.menuItems["Duplicate Tab"].waitForExistence(timeout: 3))
        for title in ["Close Other Tabs", "Close File Tabs Above", "Close File Tabs Below"] {
            XCTAssertTrue(app.menuItems[title].exists)
            XCTAssertFalse(app.menuItems[title].isEnabled)
        }
        app.typeKey(.escape, modifierFlags: [])
    }

    func testHoverSurvivesSelectionAndSidebarReopeningUnderStillPointer() throws {
        let (app, _) = try launchSidebar(withFileTab: true)
        defer { app.terminate() }
        let tab = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "vvterm.sessions.tab.")).firstMatch
        let close = app.buttons["Close Tab"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        app.buttons["vvterm.sidebar.addServer"].hover()
        let frame = tab.frame
        tab.hover()
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        XCTAssertEqual(tab.frame.width, frame.width, accuracy: 1)
        tab.click()
        XCTAssertTrue(close.isHittable)
        XCTAssertEqual(tab.frame.width, frame.width, accuracy: 1)

        // Only the sidebar moves. There is no mouse move to repair a missed enter.
        app.typeKey("s", modifierFlags: [.command, .control])
        XCTAssertTrue(tab.waitForNonExistence(timeout: 3))
        app.typeKey("s", modifierFlags: [.command, .control])
        XCTAssertTrue(tab.waitForExistence(timeout: 3))
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        XCTAssertTrue(close.isHittable)
        app.buttons["vvterm.sidebar.addServer"].hover()
        XCTAssertTrue(close.waitForNonExistence(timeout: 3))
    }

    func testHoveringOverTabRevealsCloseAndCancelKeepsTheTab() throws {
        let (app, _) = try launchSidebar(withFileTab: true)
        defer { app.terminate() }
        let tab = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "vvterm.sessions.tab.")).firstMatch
        let close = app.buttons["Close Tab"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        app.buttons["vvterm.sidebar.addServer"].hover()
        XCTAssertFalse(close.exists)
        tab.hover()
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        close.click()
        let confirm = app.buttons["vvterm.sessions.confirmRemoval"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        app.buttons["Cancel"].click()
        XCTAssertTrue(tab.exists)
    }

    func testFooterFiltersByTextAndOpensEnvironmentChoices() throws {
        let (app, id) = try launchSidebar()
        defer { app.terminate() }

        let field = app.textFields["vvterm.sidebar.filterField"]
        let add = app.buttons["vvterm.sidebar.addServer"]
        let environment = app.descendants(matching: .any)["vvterm.sidebar.environments"].firstMatch
        add.hover()
        XCTAssertFalse(field.exists && field.isHittable)
        environment.click()
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.click()
        let query = "no-matching-server-\(UUID())"
        field.typeText(query)
        XCTAssertEqual(field.value as? String, query)
        XCTAssertTrue(app.staticTexts["No servers found."].waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        let server = app.buttons["vvterm.sessions.server.\(id)"]
        XCTAssertTrue(server.waitForExistence(timeout: 3))
        environment.click()
        XCTAssertTrue(app.buttons["All Environments"].waitForExistence(timeout: 3))
        app.buttons["Staging"].click()
        XCTAssertTrue(server.waitForNonExistence(timeout: 3))
        app.buttons["All Environments"].click()
        XCTAssertTrue(server.waitForExistence(timeout: 3))
        app.buttons["New Environment"].click()
        let form = app.textFields["Environment name"]
        XCTAssertTrue(form.waitForExistence(timeout: 3) || app.staticTexts["Custom Environments"].exists)
    }

    func testHoverShowsServerOptionsAndKeepsTheHeadingInPlace() throws {
        let (app, id) = try launchSidebar()
        defer { app.terminate() }
        let title = app.buttons["vvterm.sessions.server.\(id)"]
        let options = app.descendants(matching: .any)["vvterm.sessions.options.\(id)"].firstMatch
        let connect = app.buttons["vvterm.serverList.connect.\(id)"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        app.buttons["vvterm.sidebar.addServer"].hover()
        XCTAssertFalse(options.exists && options.isHittable)
        let frame = title.frame
        title.hover()
        XCTAssertTrue(options.waitForExistence(timeout: 3))
        XCTAssertEqual(title.frame, frame)
        options.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(app.menuItems["Server Settings"].waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        title.click()
        XCTAssertTrue(connect.waitForNonExistence(timeout: 3))
        title.click()
        XCTAssertTrue(connect.waitForExistence(timeout: 3))
    }

    func testNewTabAppearsBesideOptionsAndOpensACollapsedGroup() throws {
        let (app, id) = try launchSidebar(withFileTab: true)
        defer { app.terminate() }
        let heading = app.buttons["vvterm.sessions.server.\(id)"]
        let newTab = app.buttons["vvterm.sessions.addTab.\(id)"]
        let tabs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "vvterm.sessions.tab."))
        XCTAssertTrue(tabs.firstMatch.waitForExistence(timeout: 3))
        app.buttons["vvterm.sidebar.addServer"].hover()
        XCTAssertFalse(newTab.exists && newTab.isHittable)
        heading.hover()
        XCTAssertTrue(newTab.waitForExistence(timeout: 3))
        XCTAssertEqual(newTab.frame.midY, heading.frame.midY, accuracy: 1)
        heading.click()
        XCTAssertTrue(tabs.firstMatch.waitForNonExistence(timeout: 3))
        let files = app.buttons["vvterm.sessions.addFiles.\(id)"]
        XCTAssertTrue(files.waitForExistence(timeout: 3))
        files.hover()
        XCTAssertTrue(newTab.isHittable)
        newTab.hover()
        XCTAssertTrue(newTab.isHittable)
        newTab.click()
        XCTAssertTrue(tabs.element(boundBy: 1).waitForExistence(timeout: 3))
    }

    func testDraggingHeadingMovesTheGroupWithItsTabs() throws {
        let other = UUID().uuidString
        let (app, id) = try launchSidebar(withFileTab: true, otherServerID: other)
        defer { app.terminate() }
        let studio = app.buttons["vvterm.sessions.server.\(id)"]
        let warehouse = app.buttons["vvterm.sessions.server.\(other)"]
        let tab = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "vvterm.sessions.tab.")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 3))
        XCTAssertLessThan(tab.frame.midY, warehouse.frame.midY)
        let start = warehouse.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        let end = studio.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.1))
        start.click(forDuration: 0.5, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        let moved = expectation(for: NSPredicate { _, _ in warehouse.frame.midY < studio.frame.midY }, evaluatedWith: app)
        wait(for: [moved], timeout: 3)
        XCTAssertLessThan(studio.frame.midY, tab.frame.midY)
        studio.click()
        XCTAssertTrue(tab.waitForNonExistence(timeout: 3))
    }

    private func launchSidebar(withFileTab: Bool = false, otherServerID: String? = nil) throws -> (XCUIApplication, String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        let workspace = UUID().uuidString
        let server = UUID().uuidString
        let environments: [[String: Any]] = [
            ["id": "00000000-0000-0000-0000-000000000001", "name": "Production", "shortName": "Prod",
             "colorHex": "#34C759", "isBuiltIn": true],
            ["id": "00000000-0000-0000-0000-000000000002", "name": "Staging", "shortName": "Stag",
             "colorHex": "#FF9500", "isBuiltIn": true]
        ]
        func argument(_ records: Any) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: records)
            return "<" + data.map { String(format: "%02x", $0) }.joined() + ">"
        }
        var servers: [[String: Any]] = [
            ["id": server, "workspaceId": workspace, "name": "Studio", "host": "127.0.0.1",
             "port": 1, "username": "test", "createdAt": 0]
        ]
        if let otherServerID {
            servers.append(["id": otherServerID, "workspaceId": workspace, "name": "Warehouse",
                            "host": "127.0.0.1", "port": 1, "username": "test", "createdAt": 1])
        }
        app.launchArguments = [
            "-hasSeenWelcome", "YES", "-iCloudSyncEnabled", "NO", "-serverListLayout", "grouped",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-com.vivy.vvterm.workspaces", try argument([
                ["id": workspace, "name": "Sidebar", "colorHex": "#007AFF", "order": 0,
                 "environments": environments, "createdAt": 0, "updatedAt": 0]
            ]),
            "-com.vivy.vvterm.servers", try argument(servers)
        ]
        if withFileTab {
            app.launchArguments += ["-remoteFileTabsSnapshot.v1", try argument([
                "schemaVersion": 1, "selectedTabByServer": [:],
                "tabsByServer": [server: [["id": UUID().uuidString, "serverId": server, "seedPath": "/home", "createdAt": 0]]]
            ])]
        }
        app.launch()
        app.activate()
        let add = app.buttons["vvterm.sidebar.addServer"]
        if !add.waitForExistence(timeout: 3) { app.typeKey("n", modifierFlags: .command) }
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        return (app, server)
    }
}
#endif
