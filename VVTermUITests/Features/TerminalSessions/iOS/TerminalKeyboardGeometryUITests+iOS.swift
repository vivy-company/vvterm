#if os(iOS)
import XCTest

final class TerminalKeyboardGeometryUITests: TerminalKeyboardUITestCase {
    @MainActor
    func testReturningFromFullScreenCoverStillResizesForDockedKeyboard() throws {
        let app = launchKeyboardHarness(
            preservesTerminalSize: false, simulatesKeyboardFrames: true
        )
        waitForTerminal(in: app).tap()
        app.buttons["vvterm.keyboardTest.menu"].tap()
        app.buttons["vvterm.keyboardTest.menu.cover"].tap()
        let close = app.buttons["vvterm.keyboardTest.cover.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))

        app.buttons["vvterm.keyboardTest.geometry.floating"].tap()
        wait(for: app.staticTexts["vvterm.keyboardTest.diagnostics"],
             labelContaining: "keyboardPresentation=floating", timeout: 5,
             diagnostics: diagnosticsText(in: app))
        let fullRows = try requiredDiagnosticMetric("gridRows", in: app)
        app.buttons["vvterm.keyboardTest.geometry.docked"].tap()
        waitForDiagnosticMetrics(in: app) { metrics in
            guard let rows = metrics["gridRows"] else { return false }
            return rows < fullRows
        }
        app.buttons["vvterm.keyboardTest.geometry.floating"].tap()
        waitForDiagnosticMetrics(in: app) { $0["gridRows"] == fullRows }
        assertTerminalViewportValid(in: app)
    }

    @MainActor
    func testFloatingRedrawDoesNotMoveOrResizeWithPreservationOn() throws {
        try assertFloatingRedrawStable(preserves: true)
    }

    @MainActor
    func testFloatingRedrawDoesNotMoveOrResizeWithPreservationOff() throws {
        try assertFloatingRedrawStable(preserves: false)
    }

    @MainActor
    private func assertFloatingRedrawStable(preserves: Bool) throws {
        let app = launchKeyboardHarness(
            preservesTerminalSize: preserves, simulatesKeyboardFrames: true
        )
        waitForTerminal(in: app).tap()
        app.buttons["vvterm.keyboardTest.geometry.floating"].tap()
        wait(for: app.staticTexts["vvterm.keyboardTest.diagnostics"],
             labelContaining: "keyboardPresentation=floating", timeout: 5,
             diagnostics: diagnosticsText(in: app))
        let rows = try requiredDiagnosticMetric("gridRows", in: app)
        let resizes = try requiredDiagnosticMetric("gridResizes", in: app)
        let top = try requiredDiagnosticMetric("terminalTop", in: app)
        for _ in 0..<3 {
            app.buttons["vvterm.keyboardTest.cursor.bottom"].tap()
            app.buttons["vvterm.keyboardTest.geometry.floating"].tap()
            XCTAssertEqual(try requiredDiagnosticMetric("gridRows", in: app), rows)
            XCTAssertEqual(try requiredDiagnosticMetric("gridResizes", in: app), resizes)
            XCTAssertEqual(try requiredDiagnosticMetric("terminalTop", in: app), top)
            assertTerminalViewportValid(in: app)
        }
    }

    @MainActor
    func testDockedFloatingDockedGeometryKeepsSurfaceAndViewportValid() throws {
        let app = launchKeyboardHarness(
            preservesTerminalSize: true,
            simulatesKeyboardFrames: true
        )
        let terminal = waitForTerminal(in: app)
        terminal.tap()

        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        let stableGridRows = try requiredDiagnosticMetric("gridRows", in: app)
        let stableGridResizes = try requiredDiagnosticMetric("gridResizes", in: app)
        for identifier in [
            "vvterm.keyboardTest.geometry.docked",
            "vvterm.keyboardTest.geometry.floating",
            "vvterm.keyboardTest.geometry.docked",
            "vvterm.keyboardTest.geometry.floating",
            "vvterm.keyboardTest.geometry.docked",
        ] {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.waitForExistence(timeout: 5), diagnosticsText(in: app))
            button.tap()
            wait(
                for: diagnostics,
                labelContaining: "sizePreserved=true",
                timeout: 5,
                diagnostics: diagnosticsText(in: app)
            )
            XCTAssertEqual(
                try requiredDiagnosticMetric("gridRows", in: app),
                stableGridRows,
                diagnosticsText(in: app)
            )
            XCTAssertEqual(
                try requiredDiagnosticMetric("gridResizes", in: app),
                stableGridResizes,
                diagnosticsText(in: app)
            )
            assertTerminalViewportValid(in: app)
        }

        let hiddenButton = app.buttons["vvterm.keyboardTest.geometry.hidden"]
        XCTAssertTrue(hiddenButton.waitForExistence(timeout: 5), diagnosticsText(in: app))
        hiddenButton.tap()
        wait(
            for: diagnostics,
            labelContaining: "sizePreserved=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )

        terminal.typeText("g")
        wait(
            for: diagnostics,
            labelContaining: "inputHex=67",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
    }

    @MainActor
    func testDockedAccessoryUsesOwningTerminalDarkAppearance() throws {
        let app = launchKeyboardHarness(
            simulatesKeyboardFrames: true,
            simulatesDetachedLightAccessoryHost: true
        )
        let terminal = waitForTerminal(in: app)
        terminal.tap()

        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        let dockedButton = app.buttons["vvterm.keyboardTest.geometry.docked"]
        XCTAssertTrue(dockedButton.waitForExistence(timeout: 5), diagnosticsText(in: app))
        dockedButton.tap()

        for expectedDiagnostic in [
            "accessoryOwnerStyle=dark",
            "accessoryHostStyle=light",
            "accessoryResolvedStyle=dark",
            "accessoryAppearance=dark",
        ] {
            wait(
                for: diagnostics,
                labelContaining: expectedDiagnostic,
                timeout: 5,
                diagnostics: diagnosticsText(in: app)
            )
        }
    }

    @MainActor
    func testPrivacyResumeRestoresDockedAccessoryDarkAppearance() throws {
        let app = launchKeyboardHarness(
            privacyModeEnabled: true,
            simulatesKeyboardFrames: true,
            simulatesDetachedLightAccessoryHost: true,
            simulatesStaleLightAccessoryCacheOnResume: true
        )
        let terminal = waitForTerminal(in: app)
        terminal.tap()

        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        let dockedButton = app.buttons["vvterm.keyboardTest.geometry.docked"]
        XCTAssertTrue(dockedButton.waitForExistence(timeout: 5), diagnosticsText(in: app))
        dockedButton.tap()
        wait(
            for: diagnostics,
            labelContaining: "accessoryAppearance=dark",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )

        app.buttons["vvterm.keyboardTest.privacy.shield"].tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["vvterm.keyboardTest.privacyShield"]
                .waitForExistence(timeout: 5),
            diagnosticsText(in: app)
        )

        app.buttons["vvterm.keyboardTest.privacy.resume"].tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["vvterm.keyboardTest.privacyShield"]
                .waitForNonExistence(timeout: 5),
            diagnosticsText(in: app)
        )
        dockedButton.tap()
        wait(
            for: diagnostics,
            labelContaining: "cachedTerminalBackground=#ffffff",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )

        for expectedDiagnostic in [
            "reconnect=connected",
            "accessoryAttached=true",
            "accessoryOwnerStyle=dark",
            "accessoryHostStyle=light",
            "accessoryResolvedStyle=dark",
            "accessoryAppearance=dark",
        ] {
            wait(
                for: diagnostics,
                labelContaining: expectedDiagnostic,
                timeout: 5,
                diagnostics: diagnosticsText(in: app)
            )
        }
    }
}
#endif
