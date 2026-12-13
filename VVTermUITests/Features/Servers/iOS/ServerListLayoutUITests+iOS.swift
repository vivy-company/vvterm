#if os(iOS)
import CoreImage
import XCTest

@MainActor
final class ServerListLayoutUITests: XCTestCase {
    let filePath = "/home/projects/VVTerm/Improve Settings Icon Backgrounds and Grouped Server Navigation/Workspace"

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
}
#endif
