#if os(iOS)
import CoreImage
import XCTest

@MainActor
final class ServerListLayoutUITests: XCTestCase {
    private let filePath = "/home/projects/VVTerm/Improve Settings Icon Backgrounds and Grouped Server Navigation/Workspace"

    func testLongGroupNameKeepsOneHeaderLine() throws {
        let app = XCUIApplication()
        let serverID = UUID().uuidString
        let otherID = UUID().uuidString
        let name = Array(repeating: "Development server", count: 12).joined(separator: " ")
        try configure(app, serverID: serverID, otherID: otherID, serverName: name)
        app.launchArguments += ["-serverListLayout", "grouped"]
        app.launch()
        defer { app.terminate() }

        let long = app.buttons["vvterm.sessions.server.\(serverID)"]
        let short = app.buttons["vvterm.sessions.server.\(otherID)"]
        let toggle = app.buttons["vvterm.sidebar.toggle"]
        if !long.isHittable && toggle.isHittable { toggle.tap() }
        XCTAssertTrue(long.waitForExistence(timeout: 8))
        XCTAssertEqual(long.label, name)
        XCTAssertEqual(long.frame.height, short.frame.height, accuracy: 1)
        XCTAssertTrue(app.buttons["vvterm.sessions.options.\(serverID)"].isHittable)
    }

    func testCompactPhoneSearchAndFilterFollowTheToolbar() throws {
        let app = XCUIApplication()
        try configure(app, serverID: UUID().uuidString, otherID: UUID().uuidString)
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone && window.frame.width < 800,
                          "Requires a single-column phone layout.")
        let settings = app.buttons["vvterm.serverList.settings"]
        let add = app.buttons["vvterm.serverList.add"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))

        let search = app.buttons["vvterm.serverList.search"]
        let filter = app.buttons["vvterm.serverList.environmentFilter"]
        if abs(settings.frame.midX - add.frame.midX) < 4 {
            XCTAssertEqual(search.frame.midX, add.frame.midX, accuracy: 4)
            XCTAssertEqual(filter.frame.midX, add.frame.midX, accuracy: 4)
            XCTAssertLessThan(search.frame.midY, filter.frame.midY)
        } else {
            XCTAssertEqual(filter.frame.midX, add.frame.midX, accuracy: 1)
            XCTAssertGreaterThan(search.frame.midX, window.frame.midX)
            XCTAssertLessThan(search.frame.midX, filter.frame.midX)
            XCTAssertEqual(search.frame.midY, filter.frame.midY, accuracy: 2)
        }
        XCTAssertGreaterThan(search.frame.midY, window.frame.midY)
        search.tap()
        XCTAssertTrue(app.textFields["vvterm.serverList.searchField"].waitForExistence(timeout: 5))
        app.buttons["vvterm.serverList.closeSearch"].tap()
        filter.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Staging")).firstMatch.waitForExistence(timeout: 5))
    }

    func testEmptyDetailCanReopenWidePhoneSidebar() throws {
        let app = XCUIApplication()
        let serverID = UUID().uuidString
        try configure(app, serverID: serverID, otherID: UUID().uuidString)
        app.launchArguments += ["-serverListLayout", "grouped"]
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone && window.frame.width >= 800,
                          "Requires the open Duo display.")
        let header = app.buttons["vvterm.sessions.server.\(serverID)"]
        if header.isHittable {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.7)).tap()
        }
        let toggle = app.buttons["vvterm.sidebar.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        if !header.isHittable {
            XCTAssertTrue(toggle.isHittable)
            toggle.tap()
        }
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertTrue(header.isHittable)
        let connect = app.buttons["vvterm.serverList.connect.\(serverID)"]
        XCTAssertGreaterThan(connect.frame.width, window.frame.width * 0.34)
        let add = app.buttons["vvterm.serverList.add"].frame
        let filter = app.buttons["vvterm.serverList.environmentFilter"].frame
        XCTAssertEqual(filter.midX, add.midX, accuracy: 2)
        XCTAssertEqual(window.frame.maxY - filter.midY, add.midY - window.frame.minY, accuracy: 2)
    }

    func testExpandedSidebarSearchStaysInItsColumn() throws {
        let app = XCUIApplication()
        try configure(app, serverID: UUID().uuidString, otherID: UUID().uuidString, withFileTab: true)
        app.launchArguments += ["-serverListLayout", "grouped"]
        app.launch()
        defer { app.terminate() }
        let files = sessionTabs(in: app).firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 8))
        files.tap()
        let workspace = app.buttons["vvterm.sidebar.workspace"]
        try XCTSkipUnless(workspace.isHittable, "Requires a visible sidebar beside the detail.")
        let list = app.descendants(matching: .any)["vvterm.serverList.list"].firstMatch
        let search = app.buttons["vvterm.serverList.search"]
        let filter = app.buttons["vvterm.serverList.environmentFilter"]
        XCTAssertTrue(search.isHittable)
        XCTAssertFalse(app.searchFields["Search servers"].exists)
        XCTAssertLessThan(search.frame.midX, filter.frame.midX)
        XCTAssertEqual(search.frame.midY, filter.frame.midY, accuracy: 2)
        XCTAssertGreaterThan(search.frame.midY, list.frame.midY)
        if UIDevice.current.userInterfaceIdiom == .pad {
            let add = app.buttons["vvterm.serverList.add"].frame
            let window = app.windows.firstMatch.frame
            XCTAssertEqual(filter.frame.midX, add.midX, accuracy: 2)
            XCTAssertEqual(window.maxY - filter.frame.midY, add.midY - window.minY, accuracy: 2)
        }
        search.tap()
        let field = app.textFields["vvterm.serverList.searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(field.frame.minX, list.frame.minX)
        XCTAssertLessThanOrEqual(field.frame.maxX, list.frame.maxX)
        field.typeText("Worker")
        XCTAssertTrue(files.waitForNonExistence(timeout: 5))
        app.buttons["vvterm.serverList.closeSearch"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        XCTAssertTrue(search.isHittable)
        filter.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.5)).tap()
        let staging = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Staging")).firstMatch
        XCTAssertTrue(staging.waitForExistence(timeout: 5))
    }

    func testExpandedGroupedSidebarMatchesServerListBesideFiles() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let context = CIContext()

        func backgroundColors(layout: String, appearance: String) throws -> [[UInt8]] {
            try configure(app, serverID: UUID().uuidString, otherID: UUID().uuidString, withFileTab: true)
            app.launchArguments += ["-serverListLayout", layout, "-appearanceMode", appearance]
            app.launch()
            defer { app.terminate() }
            let window = app.windows.firstMatch
            try XCTSkipUnless(window.frame.width >= 800 || UIDevice.current.userInterfaceIdiom == .pad,
                              "Requires a two-column window.")
            let files = sessionTabs(in: app).firstMatch
            let toggle = app.buttons["vvterm.sidebar.toggle"]
            if !files.isHittable && toggle.isHittable { toggle.tap() }
            XCTAssertTrue(files.waitForExistence(timeout: 8))
            files.tap()
            if !files.isHittable && toggle.isHittable { toggle.tap() }
            XCTAssertTrue(files.isSelected)
            let screenshot = window.screenshot()
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = "\(layout)-\(appearance)"
            add(attachment)
            let image = try XCTUnwrap(CIImage(data: screenshot.pngRepresentation, options: [.applyOrientationProperty: true]))
            // Sample empty space below the server rows and file controls.
            return [0.12, 0.8].map { fraction in
                let bounds = CGRect(x: floor(image.extent.width * fraction), y: floor(image.extent.height * 0.24),
                                    width: 1, height: 1)
                var pixel = [UInt8](repeating: 0, count: 4)
                context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: bounds, format: .RGBA8, colorSpace: nil)
                return pixel
            }
        }

        for appearance in ["light", "dark"] {
            let reference = try backgroundColors(layout: "list", appearance: appearance)
            let grouped = try backgroundColors(layout: "grouped", appearance: appearance)
            XCTAssertEqual(grouped, reference, appearance)
            XCTAssertNotEqual(grouped[0], grouped[1], appearance)
        }
    }

    func testGroupedBackgroundContinuesBehindTheToolbar() throws {
        let app = XCUIApplication()
        let serverID = UUID().uuidString
        for appearance in ["light", "dark"] {
            try configure(app, serverID: serverID, otherID: UUID().uuidString)
            app.launchArguments += ["-serverListLayout", "grouped", "-appearanceMode", appearance]
            app.launch()
            defer { app.terminate() }

            let header = app.buttons["vvterm.sessions.server.\(serverID)"]
            XCTAssertTrue(header.waitForExistence(timeout: 8))
            let bar = app.navigationBars.firstMatch.frame
            let screenshot = app.screenshot().image
            let image = CIImage(cgImage: try XCTUnwrap(screenshot.cgImage))
            let scale = image.extent.width / app.frame.width
            let context = CIContext()
            // The leading margin is clear of buttons, status text and server rows.
            func marginColor(at y: CGFloat) -> [UInt8] {
                let bounds = CGRect(x: 4 * scale, y: image.extent.maxY - ceil(y * scale), width: 1, height: 1)
                var pixel = [UInt8](repeating: 0, count: 4)
                context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: bounds, format: .RGBA8, colorSpace: nil)
                return pixel
            }
            let background = marginColor(at: header.frame.midY)
            XCTAssertEqual(marginColor(at: bar.midY), background, appearance)
            if bar.minY > 1 {
                XCTAssertEqual(marginColor(at: bar.minY - 1), background, appearance)
            }
        }
    }

    func testClassicListOpensOnlyFilesWhenTerminalIsHidden() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let id = UUID().uuidString
        try configure(app, serverID: id, otherID: UUID().uuidString)
        app.launchArguments += [
            "-serverListLayout", "list",
            "-connectionViewTabConfiguration", try dataArgument([
                "order": ["terminal", "files", "stats"],
                "visibleTabs": ["files"], "defaultTab": "files"
            ])
        ]
        app.launch()
        defer { app.terminate() }
        let server = app.buttons["vvterm.serverList.server.\(id)"]
        XCTAssertTrue(server.waitForExistence(timeout: 8))
        server.tap()
        let back = app.buttons["vvterm.terminal.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
        let tabs = sessionTabs(in: app)
        XCTAssertTrue(tabs.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(tabs.count, 1)
        XCTAssertEqual(tabs.firstMatch.label, "Files")
    }

    func testHiddenTerminalHasNoNewTabAction() throws {
        let app = XCUIApplication()
        let serverID = UUID().uuidString
        try configure(app, serverID: serverID, otherID: UUID().uuidString, withFileTab: true)
        app.launchArguments += [
            "-serverListLayout", "grouped",
            "-connectionViewTabConfiguration", try dataArgument([
                "order": ["terminal", "files", "stats"],
                "visibleTabs": ["files", "stats"], "defaultTab": "files"
            ])
        ]
        app.launch()
        defer { app.terminate() }
        let file = sessionTabs(in: app).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        XCTAssertEqual(file.label, filePath)
        XCTAssertFalse(app.buttons["vvterm.sessions.addTab.\(serverID)"].exists)
    }

    func testGroupedLayoutPersistsAndOpensTheServerTab() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let serverID = UUID().uuidString
        let otherID = UUID().uuidString
        try configure(app, serverID: serverID, otherID: otherID)
        app.launch()
        defer { app.terminate() }
        selectLayout("Grouped by Server", in: app)

        let connect = app.buttons["vvterm.serverList.connect.\(serverID)"]
        let serverRow = app.buttons["vvterm.serverList.server.\(serverID)"]
        XCTAssertTrue(connect.waitForExistence(timeout: 8))
        XCTAssertFalse(serverRow.exists)
        XCTAssertEqual(connect.label, "Connect")
        let list = app.descendants(matching: .any).matching(identifier: "vvterm.serverList.list").firstMatch
        XCTAssertFalse(list.staticTexts["Servers"].exists)

        let filter = app.buttons["vvterm.serverList.environmentFilter"]
        let search = app.buttons["vvterm.serverList.search"]
        let field = app.textFields["vvterm.serverList.searchField"]
        XCTAssertFalse(field.exists)
        XCTAssertGreaterThanOrEqual(list.frame.maxY, app.frame.maxY - 1)
        XCTAssertLessThan(filter.frame.maxY, list.frame.maxY)
        let filterX = filter.frame.midX
        let searchWidth = search.frame.width
        search.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(filter.frame.midX, filterX, accuracy: 1)
        field.typeText("Worker")
        XCTAssertFalse(connect.waitForExistence(timeout: 1))
        XCTAssertTrue(app.buttons["vvterm.sessions.server.\(otherID)"].exists)
        app.buttons["vvterm.serverList.closeSearch"].tap()
        XCTAssertTrue(connect.waitForExistence(timeout: 5))
        XCTAssertFalse(field.exists)
        XCTAssertEqual(search.frame.width, searchWidth, accuracy: 1)
        search.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, field.placeholderValue)
        app.buttons["vvterm.serverList.closeSearch"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(filter.isHittable)
        XCTAssertGreaterThan(filter.frame.midY, app.frame.midY)
        let filterCenter = filter.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        filterCenter.withOffset(CGVector(dx: 17, dy: 0)).tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Staging")).firstMatch.tap()
        XCTAssertFalse(connect.waitForExistence(timeout: 1))
        filterCenter.withOffset(CGVector(dx: 0, dy: -17)).tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "All")).firstMatch.tap()
        XCTAssertTrue(connect.waitForExistence(timeout: 5))

        app.buttons["vvterm.sessions.options.\(serverID)"].tap()
        app.buttons["Server Settings"].tap()
        app.buttons["Cancel"].tap()
        XCTAssertTrue(connect.waitForExistence(timeout: 5))

        let studio = app.buttons["vvterm.sessions.server.\(serverID)"]
        let worker = app.buttons["vvterm.sessions.server.\(otherID)"]
        XCTAssertLessThan(studio.frame.midY, worker.frame.midY)
        let drop = app.buttons["vvterm.serverList.connect.\(otherID)"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        studio.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5))
            .press(forDuration: 1, thenDragTo: drop, withVelocity: .slow, thenHoldForDuration: 0)
        XCTAssertGreaterThan(studio.frame.midY, worker.frame.midY)
        app.terminate()
        app.launch()
        XCTAssertTrue(connect.waitForExistence(timeout: 8), app.debugDescription)

        XCTAssertGreaterThan(studio.frame.midY, worker.frame.midY)
        connect.tap()
        let back = app.buttons["vvterm.terminal.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
        let tabs = sessionTabs(in: app)
        XCTAssertTrue(tabs.firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(connect.exists)
        let tab = tabs.matching(identifier: tabs.firstMatch.identifier).firstMatch
        tab.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        XCTAssertEqual(tabs.count, 1)

        selectLayout("Server List", in: app)
        XCTAssertTrue(serverRow.waitForExistence(timeout: 8))
        XCTAssertTrue(tab.exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(serverRow.waitForExistence(timeout: 8))
        XCTAssertFalse(connect.exists)
    }

    func testDraggingAGroupKeepsItsTabsAndNewTabButton() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let serverID = UUID().uuidString
        let otherID = UUID().uuidString
        try configure(app, serverID: serverID, otherID: otherID, withFileTab: true)
        app.launchArguments += ["-serverListLayout", "grouped"]
        app.launch()
        defer { app.terminate() }

        let fileTab = sessionTabs(in: app).firstMatch
        XCTAssertTrue(fileTab.waitForExistence(timeout: 8))
        XCTAssertEqual(fileTab.label, filePath)
        XCTAssertEqual(fileTab.value as? String, "Ready")
        XCTAssertFalse(fileTab.staticTexts["Ready"].exists)
        try assertPlainOuterEdges(of: fileTab)
        let add = app.buttons["vvterm.sessions.addTab.\(serverID)"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        XCTAssertEqual(add.label, "New Tab")
        XCTAssertGreaterThan(add.frame.midY, fileTab.frame.maxY)
        let header = app.buttons["vvterm.sessions.server.\(serverID)"]
        let worker = app.buttons["vvterm.sessions.server.\(otherID)"]
        let destination = app.buttons["vvterm.serverList.connect.\(otherID)"]
        XCTAssertLessThan(add.frame.width, destination.frame.width)
        XCTAssertLessThanOrEqual(fileTab.frame.minY - header.frame.maxY, 8)
        header.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            .press(forDuration: 0.8, thenDragTo: destination.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)),
                   withVelocity: .slow, thenHoldForDuration: 0)
        XCTAssertGreaterThan(header.frame.midY, worker.frame.midY)
        XCTAssertGreaterThan(fileTab.frame.midY, header.frame.midY)
        header.tap()
        XCTAssertFalse(add.exists)
        header.tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let back = app.buttons["vvterm.terminal.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
        let tabs = sessionTabs(in: app)
        XCTAssertEqual(tabs.count, 2)
        XCTAssertFalse(app.staticTexts["SSH"].exists)
        XCTAssertFalse(app.staticTexts["tmux"].exists)

        let terminal = tabs.matching(NSPredicate(format: "label != %@", filePath)).firstMatch
        XCTAssertEqual(fileTab.frame.height, terminal.frame.height, accuracy: 1)
        let title = terminal.label
        terminal.press(forDuration: 0.8)
        app.buttons["Details"].tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[title].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Path"].exists)
        app.buttons["Close"].tap()

        terminal.swipeLeft()
        let close = app.buttons.matching(identifier: "Close Tab")
        XCTAssertTrue(close.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(close.count, 1)
        XCTAssertLessThan(close.firstMatch.frame.width, 2 * close.firstMatch.frame.height)
        close.firstMatch.tap()
        app.alerts.buttons["vvterm.sessions.confirmRemoval"].firstMatch.tap()
        XCTAssertTrue(terminal.waitForNonExistence(timeout: 5))
        XCTAssertEqual(tabs.count, 1)
        XCTAssertEqual(tabs.firstMatch.label, filePath)
    }

    private func sessionTabs(in app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "vvterm.sessions.tab."))
    }

    private func assertPlainOuterEdges(of row: XCUIElement) throws {
        let screenshot = row.screenshot().image
        let image = CIImage(cgImage: try XCTUnwrap(screenshot.cgImage))
        let context = CIContext()
        func color(at y: CGFloat) -> [UInt8] {
            var pixel = [UInt8](repeating: 0, count: 4)
            let bounds = CGRect(x: floor(image.extent.midX), y: y, width: 1, height: 1)
            context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: bounds, format: .RGBA8, colorSpace: nil)
            return pixel
        }
        let inset = 3 * screenshot.scale
        let last = image.extent.height - 1
        XCTAssertEqual(color(at: 0), color(at: inset))
        XCTAssertEqual(color(at: last), color(at: last - inset))
    }

    private func configure(_ app: XCUIApplication, serverID: String, otherID: String, withFileTab: Bool = false, serverName: String = "Studio") throws {
        let workspaceID = UUID().uuidString
        // Supply a saved server without credentials or a live SSH service.
        let servers = try dataArgument([[
            "id": serverID, "workspaceId": workspaceID, "name": serverName,
            "host": "127.0.0.1", "port": 1, "username": "test", "createdAt": 1,
        ], [
            "id": otherID, "workspaceId": workspaceID, "name": "Worker",
            "host": "127.0.0.1", "port": 1, "username": "test", "createdAt": 2,
        ]])
        let workspaces = try dataArgument([[
            "id": workspaceID, "name": "Layout Test", "colorHex": "#007AFF",
            "order": 0, "environments": [], "createdAt": 0, "updatedAt": 0,
        ]])
        let fileTabs: [String: [[String: Any]]] = withFileTab ? [
            serverID: [["id": UUID().uuidString, "serverId": serverID, "seedPath": filePath, "createdAt": 0]]
        ] : [:]
        app.launchArguments = [
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-hasSeenWelcome", "YES", "-iCloudSyncEnabled", "NO",
            "-security.fullAppLockEnabled", "NO",
            "-terminalTabsSnapshot.v1", try dataArgument(["version": 3, "servers": []]),
            "-remoteFileTabsSnapshot.v1", try dataArgument([
                "schemaVersion": 1, "tabsByServer": fileTabs, "selectedTabByServer": [:],
            ]),
            "-com.vivy.vvterm.servers", servers,
            "-com.vivy.vvterm.workspaces", workspaces,
        ]
    }

    private func selectLayout(_ title: String, in app: XCUIApplication) {
        let settings = app.buttons["vvterm.serverList.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        app.buttons["vvterm.settings.route.navigationAndStats"].tap()
        app.buttons["vvterm.settings.serverListLayout"].tap()
        app.buttons[title].tap()
        app.navigationBars["Server Views"].buttons["Settings"].tap()
        app.buttons["vvterm.settings.close"].tap()
    }

    private func dataArgument(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value)
        return "<" + data.map { String(format: "%02x", $0) }.joined() + ">"
    }
}
#endif
