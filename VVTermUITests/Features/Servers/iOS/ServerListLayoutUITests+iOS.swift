#if os(iOS)
import CoreImage
import XCTest

@MainActor
final class ServerListLayoutUITests: XCTestCase {
    private let filePath = "/home/projects/VVTerm/Improve Settings Icon Backgrounds and Grouped Server Navigation/Workspace"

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
        XCTAssertGreaterThan(search.frame.midX, app.frame.midX)
        XCTAssertLessThan(search.frame.midX, filter.frame.midX)
        XCTAssertEqual(search.frame.midY, filter.frame.midY, accuracy: 2)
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

    private func configure(_ app: XCUIApplication, serverID: String, otherID: String, withFileTab: Bool = false) throws {
        let workspaceID = UUID().uuidString
        // Supply a saved server without credentials or a live SSH service.
        let servers = try dataArgument([[
            "id": serverID, "workspaceId": workspaceID, "name": "Studio",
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
