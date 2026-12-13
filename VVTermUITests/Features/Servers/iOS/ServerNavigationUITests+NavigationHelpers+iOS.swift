#if os(iOS)
import XCTest
import UIKit

extension ServerNavigationUITests {
    @MainActor
    func launchNavigationHarness(
        privacyModeEnabled: Bool = false,
        freshConnection: Bool = false,
        inputMode: String = "direct"
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.terminate()
        app.launchArguments = [
            "--vvterm-ui-test-terminal-reconnect-harness",
            "--vvterm-ui-test-server-navigation",
            "--vvterm-debug-log", "keyboard",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
            "-hasSeenWelcome", "YES",
            "-serverListLayout", "list",
            "-iCloudSyncEnabled", "NO",
            "-sshAutoReconnect", "YES",
            "-terminalTmuxEnabledDefault", "NO",
            "-terminalInputMode", inputMode,
            "-security.privacyModeEnabled", privacyModeEnabled ? "YES" : "NO",
            "-security.fullAppLockEnabled", "NO",
            "-security.lockOnBackground", "NO",
        ]
        if freshConnection {
            app.launchArguments += [
                "--vvterm-ui-test-fresh-server-navigation",
                "-appearanceMode", "dark",
                "-terminalUsePerAppearanceTheme", "NO",
                "-terminalThemeName", "Aizen Dark",
                "-terminalPreserveSizeForKeyboard", "NO",
            ]
        }
        app.launch()

        let diagnostics = app.staticTexts["vvterm.reconnectTest.diagnostics"]
        if !diagnostics.waitForExistence(timeout: 5),
           app.state == .runningForeground {
            app.terminate()
            app.launch()
        }
        return app
    }

    @MainActor
    func assertTerminalBackground(in app: XCUIApplication, at point: CGPoint) throws {
        let screenshot = app.screenshot()
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let x = Int(point.x * CGFloat(image.width) / app.frame.width)
        let y = Int(point.y * CGFloat(image.height) / app.frame.height)
        XCTAssertTrue((0..<image.width).contains(x) && (0..<image.height).contains(y))
        let sample = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var pixel = [UInt8](repeating: 0, count: 4)
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        try pixel.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        for component in pixel.prefix(3) {
            XCTAssertEqual(Double(component), 26, accuracy: 3,
                           "The full terminal backdrop must use Aizen Dark, including keyboard gaps.")
        }
    }

    @MainActor
    func scrollToVisible(
        _ element: XCUIElement,
        in list: XCUIElement,
        app: XCUIApplication
    ) {
        for _ in 0..<12 where !isVisible(element, in: list) {
            list.swipeUp()
        }
        XCTAssertTrue(isVisible(element, in: list), diagnosticText(in: app))
    }

    @MainActor
    func assertPostMountServerMetadataReload(
        serverRow: XCUIElement,
        app: XCUIApplication
    ) {
        let toggle = app.buttons["vvterm.navigationTest.toggleServerMetadata"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), diagnosticText(in: app))
        toggle.tap()
        XCTAssertTrue(serverRow.waitForNonExistence(timeout: 8), diagnosticText(in: app))
        XCTAssertEqual(app.state, .runningForeground)

        toggle.tap()
        XCTAssertTrue(serverRow.waitForExistence(timeout: 8), diagnosticText(in: app))
    }

    @MainActor
    func measureNavigationRoundTrip(
        activeRow: XCUIElement,
        initialRowFrame: CGRect,
        list: XCUIElement,
        terminal: XCUIElement,
        app: XCUIApplication
    ) {
        let options = XCTMeasureOptions()
        options.iterationCount = 1
        measure(
            metrics: [XCTOSSignpostMetric.navigationTransitionMetric],
            options: options
        ) {
            tapVisible(activeRow)
            XCTAssertTrue(
                terminal.waitForExistence(timeout: 8),
                diagnosticText(in: app)
            )
            popTerminal(in: app)
            assertListPosition(
                initialRowFrame,
                activeRow: activeRow,
                list: list,
                app: app
            )
        }
    }

    @MainActor
    func popTerminal(in app: XCUIApplication) {
        let back = app.buttons["vvterm.terminal.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 8), diagnosticText(in: app))
        back.tap()
        XCTAssertTrue(
            app.navigationBars["Servers"].waitForExistence(timeout: 8),
            diagnosticText(in: app)
        )
    }

    @MainActor
    func assertListPosition(
        _ expectedFrame: CGRect,
        activeRow: XCUIElement,
        list: XCUIElement,
        app: XCUIApplication
    ) {
        XCTAssertTrue(
            activeRow.waitForExistence(timeout: 5) && isVisible(activeRow, in: list),
            "Active row left the visible list after pop. \(diagnosticText(in: app))"
        )
        XCTAssertEqual(
            activeRow.frame.midY,
            expectedFrame.midY,
            accuracy: 8,
            "Server-list scroll position changed during pop"
        )
    }

    @MainActor
    private func isVisible(_ element: XCUIElement, in container: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        return !frame.isEmpty && frame.intersects(container.frame)
    }

    @MainActor
    func tapVisible(_ element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    @MainActor
    func productionTerminal(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(identifier: "vvterm.reconnectTest.terminalSurface")
            .firstMatch
    }

    @MainActor
    func assertSession(
        terminalID: String,
        shellID: String,
        diagnostics: XCUIElement,
        app: XCUIApplication
    ) {
        wait(for: diagnostics, containing: "setup=ready state=connected", app: app)
        XCTAssertEqual(diagnosticValue("terminalId", in: diagnostics), terminalID)
        XCTAssertEqual(diagnosticValue("shellId", in: diagnostics), shellID)
    }

    @MainActor
    func wait(
        for element: XCUIElement,
        containing expected: String,
        timeout: TimeInterval = 10,
        app: XCUIApplication
    ) {
        let predicate = NSPredicate(format: "label CONTAINS %@", expected)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: timeout),
            .completed,
            "Timed out waiting for \(expected). \(diagnosticText(in: app))"
        )
    }

    @MainActor
    func diagnosticValue(_ key: String, in diagnostics: XCUIElement) -> String? {
        diagnostics.label
            .split(separator: " ")
            .first { $0.hasPrefix("\(key)=") }
            .map { String($0.dropFirst(key.count + 1)) }
    }

    @MainActor
    func diagnosticText(in app: XCUIApplication) -> String {
        app.staticTexts["vvterm.reconnectTest.diagnostics"].label
    }
}
#endif
