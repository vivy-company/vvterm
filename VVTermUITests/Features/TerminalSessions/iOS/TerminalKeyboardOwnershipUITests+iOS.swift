#if os(iOS)
import XCTest

final class TerminalKeyboardOwnershipUITests: TerminalKeyboardUITestCase {
    @MainActor
    func testCommandOptionArrowSwitchKeepsInputInSelectedPane() throws {
        let app = launchKeyboardHarness(splitPaneFocus: true)
        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        XCTAssertTrue(app.buttons["vvterm.keyboardTest.hardware.attach"].waitForExistence(timeout: 10))
        app.buttons["vvterm.keyboardTest.hardware.attach"].tap()
        wait(for: diagnostics, labelContaining: "imeProxyFirstResponder=true", timeout: 5, diagnostics: diagnosticsText(in: app))

        for index in 0..<4 {
            app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [.command, .option])
            wait(for: diagnostics, labelContaining: "focusedPane=second", timeout: 5, diagnostics: diagnosticsText(in: app))
            wait(for: diagnostics, labelContaining: "imeProxyFirstResponder=true", timeout: 5, diagnostics: diagnosticsText(in: app))
            app.typeText("b")
            wait(for: diagnostics, labelContaining: "secondInputHex=62", timeout: 5, diagnostics: diagnosticsText(in: app))

            app.typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: [.command, .option])
            wait(for: diagnostics, labelContaining: "focusedPane=first", timeout: 5, diagnostics: diagnosticsText(in: app))
            wait(for: diagnostics, labelContaining: "imeProxyFirstResponder=true", timeout: 5, diagnostics: diagnosticsText(in: app))
            app.typeText("a")
            wait(for: diagnostics, labelContaining: "firstInputHex=61", timeout: 5, diagnostics: diagnosticsText(in: app))
            wait(for: diagnostics, labelContaining: "paneShortcutActions=\((index + 1) * 2)", timeout: 5, diagnostics: diagnosticsText(in: app))
        }
    }

    @MainActor
    func testPaneShortcutReturnsToHiddenPaneAndRoutesTyping() throws {
        let app = launchKeyboardHarness(simulatesKeyboardFrames: true, splitPaneFocus: true)
        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        XCTAssertTrue(app.buttons["vvterm.keyboardTest.hardware.attach"].waitForExistence(timeout: 10))
        app.buttons["vvterm.keyboardTest.hardware.attach"].tap()
        app.buttons["vvterm.keyboardTest.hideViaToolbar"].tap()
        wait(for: diagnostics, labelContaining: "browse=true", timeout: 5, diagnostics: diagnosticsText(in: app))
        app.buttons["vvterm.keyboardTest.command.nextPane"].tap()
        wait(for: diagnostics, labelContaining: "focusedPane=second", timeout: 5, diagnostics: diagnosticsText(in: app))
        wait(for: diagnostics, labelContaining: "browse=true", timeout: 5, diagnostics: diagnosticsText(in: app))
        app.buttons["vvterm.keyboardTest.showKeyboard"].tap()
        wait(for: diagnostics, labelContaining: "userHidden=false", timeout: 5, diagnostics: diagnosticsText(in: app))
        app.buttons["vvterm.keyboardTest.command.previousPane"].tap()
        wait(for: diagnostics, labelContaining: "focusedPane=first", timeout: 5, diagnostics: diagnosticsText(in: app))
        wait(for: diagnostics, labelContaining: "imeProxyFirstResponder=true", timeout: 5, diagnostics: diagnosticsText(in: app))
        wait(for: diagnostics, labelContaining: "browse=false", timeout: 5, diagnostics: diagnosticsText(in: app))
        app.typeText("a")
        wait(for: diagnostics, labelContaining: "firstInputHex=61", timeout: 5, diagnostics: diagnosticsText(in: app))
        XCTAssertTrue(diagnostics.label.contains("secondInputHex=none"), diagnosticsText(in: app))
        app.buttons["vvterm.keyboardTest.command.nextPane"].tap()
        wait(for: diagnostics, labelContaining: "focusedPane=second", timeout: 5, diagnostics: diagnosticsText(in: app))
        app.typeText("b")
        wait(for: diagnostics, labelContaining: "secondInputHex=62", timeout: 5, diagnostics: diagnosticsText(in: app))
        XCTAssertTrue(diagnostics.label.contains("firstInputHex=61"), diagnosticsText(in: app))
    }

    @MainActor
    func testLateHardwareConnectionRemovesInferredFloatingControlsBeforeTyping() throws {
        let app = launchKeyboardHarness(simulatesKeyboardFrames: true, simulatesHardwareConnectionNotification: true)
        _ = waitForTerminal(in: app)
        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        app.buttons["vvterm.keyboardTest.geometry.docked"].tap()
        app.buttons["vvterm.keyboardTest.geometry.systemHide"].tap()
        wait(for: diagnostics, labelContaining: "userHidden=true", timeout: 5, diagnostics: diagnosticsText(in: app))
        XCTAssertTrue(app.buttons["vvterm.terminal.floating.keyboard"].waitForExistence(timeout: 5))
        app.buttons["vvterm.keyboardTest.hardware.attach"].tap()
        wait(for: diagnostics, labelContaining: "hardware=true", timeout: 5, diagnostics: diagnosticsText(in: app))
        wait(for: diagnostics, labelContaining: "userHidden=false", timeout: 5, diagnostics: diagnosticsText(in: app))
        wait(for: diagnostics, labelContaining: "accessoryHidden=true", timeout: 5, diagnostics: diagnosticsText(in: app))
        XCTAssertFalse(app.buttons["vvterm.terminal.floating.keyboard"].exists, diagnosticsText(in: app))
        app.typeText("x")
        wait(for: diagnostics, labelContaining: "inputHex=78", timeout: 5, diagnostics: diagnosticsText(in: app))
    }

    @MainActor
    func testInitialKeyboardAndOpenMenuStayStable() throws {
        let app = launchKeyboardHarness()
        _ = waitForTerminal(in: app)
        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        wait(for: diagnostics, labelContaining: "coordinatorKeyboardVisible=true",
             timeout: 10, diagnostics: diagnosticsText(in: app))
        XCTAssertTrue(app.keyboards.firstMatch.exists, diagnosticsText(in: app))
        XCTAssertTrue(diagnostics.label.contains("userHidden=false"), diagnosticsText(in: app))
        let baselineRebuilds = try requiredDiagnosticMetric("inputRebuilds", in: app)
        let baselineReloads = try requiredDiagnosticMetric("inputReloads", in: app)

        let menu = app.buttons["vvterm.keyboardTest.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        let settingsItem = app.descendants(matching: .any)["vvterm.keyboardTest.menu.settings"]
        XCTAssertTrue(settingsItem.waitForExistence(timeout: 5))
        for _ in 0..<5 {
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            XCTAssertTrue(settingsItem.exists && settingsItem.isHittable, diagnosticsText(in: app))
            XCTAssertTrue(app.keyboards.firstMatch.exists, diagnosticsText(in: app))
        }
        XCTAssertEqual(try requiredDiagnosticMetric("inputRebuilds", in: app), baselineRebuilds)
        XCTAssertEqual(try requiredDiagnosticMetric("inputReloads", in: app), baselineReloads)
    }

    @MainActor
    func testNativeDockedHideShowsFloatingControls() throws {
        try assertNativeHideShowsFloatingControls(floating: false)
    }

    @MainActor
    func testNativeFloatingHideShowsFloatingControls() throws {
        try assertNativeHideShowsFloatingControls(floating: true)
    }

    @MainActor
    private func assertNativeHideShowsFloatingControls(floating: Bool) throws {
        let app = launchKeyboardHarness(simulatesKeyboardFrames: true)
        let terminal = waitForTerminal(in: app)
        terminal.tap()
        app.buttons[floating ? "vvterm.keyboardTest.geometry.floating"
                    : "vvterm.keyboardTest.geometry.docked"].tap()
        app.buttons["vvterm.keyboardTest.geometry.systemHide"].tap()
        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        wait(for: diagnostics, labelContaining: "userHidden=true", timeout: 5,
             diagnostics: diagnosticsText(in: app))
        wait(for: diagnostics, labelContaining: "browse=true", timeout: 5,
             diagnostics: diagnosticsText(in: app))
        XCTAssertTrue(diagnostics.label.contains("hideRequests=0"))
        let keyboardButton = app.buttons["vvterm.terminal.floating.keyboard"]
        XCTAssertTrue(keyboardButton.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["vvterm.terminal.floating.voiceInput"].exists)
        terminal.tap()
        XCTAssertTrue(keyboardButton.exists)
        XCTAssertTrue(diagnostics.label.contains("userHidden=true"))
        keyboardButton.tap()
        wait(for: diagnostics, labelContaining: "userHidden=false", timeout: 5,
             diagnostics: diagnosticsText(in: app))
    }

    @MainActor
    func testRepeatedSplitPaneFocusKeepsOneInputUISessionWithoutReloadLoop() throws {
        let app = launchKeyboardHarness(splitPaneFocus: true)
        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        let firstTerminal = app.descendants(matching: .any)[
            "vvterm.keyboardTest.terminalSurface.first"
        ]
        let secondTerminal = app.descendants(matching: .any)[
            "vvterm.keyboardTest.terminalSurface.second"
        ]
        XCTAssertTrue(firstTerminal.waitForExistence(timeout: 10), diagnosticsText(in: app))
        XCTAssertTrue(secondTerminal.waitForExistence(timeout: 10), diagnosticsText(in: app))

        app.buttons["vvterm.keyboardTest.focus.first"].tap()
        firstTerminal.tap()
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=true",
            timeout: 8,
            diagnostics: diagnosticsText(in: app)
        )
        XCTAssertTrue(
            app.keyboards.firstMatch.waitForExistence(timeout: 8),
            diagnosticsText(in: app)
        )
        let baselineReloads = try diagnosticMetric("totalInputReloads", in: app)
        let baselineRebuilds = try diagnosticMetric("totalInputRebuilds", in: app)

        for index in 0..<20 {
            let focusesSecond = index.isMultiple(of: 2)
            app.buttons[
                focusesSecond
                    ? "vvterm.keyboardTest.focus.second"
                    : "vvterm.keyboardTest.focus.first"
            ].tap()
            wait(
                for: diagnostics,
                labelContaining: focusesSecond
                    ? "focusedPane=second"
                    : "focusedPane=first",
                timeout: 3,
                diagnostics: diagnosticsText(in: app)
            )
            wait(
                for: diagnostics,
                labelContaining: "softwareInputActive=true",
                timeout: 3,
                diagnostics: diagnosticsText(in: app)
            )
        }

        let finalReloads = try diagnosticMetric("totalInputReloads", in: app)
        let finalRebuilds = try diagnosticMetric("totalInputRebuilds", in: app)
        XCTAssertLessThanOrEqual(finalReloads, baselineReloads + 1, diagnosticsText(in: app))
        XCTAssertEqual(finalRebuilds, baselineRebuilds, diagnosticsText(in: app))
        XCTAssertTrue(app.keyboards.firstMatch.exists, diagnosticsText(in: app))

        app.buttons["vvterm.keyboardTest.hardware.attach"].tap()
        wait(
            for: diagnostics,
            labelContaining: "hardware=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        XCTAssertTrue(
            app.keyboards.firstMatch.waitForNonExistence(timeout: 8),
            diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "coordinatorKeyboardVisible=false",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        waitForDiagnosticMetrics(in: app) { metrics in
            guard let gap = metrics["layoutBottomGap"] else { return false }
            return gap < 100
        }

        let commands: [(button: String, action: String)] = [
            ("vvterm.keyboardTest.command.cmdD", "splitRight"),
            ("vvterm.keyboardTest.command.cmdAltLeft", "selectLeft"),
            ("vvterm.keyboardTest.command.cmdCtrlRight", "moveDividerRight"),
        ]
        for (index, command) in commands.enumerated() {
            app.buttons[command.button].tap()
            wait(
                for: diagnostics,
                labelContaining: "paneShortcutActions=\(index + 1)",
                timeout: 5,
                diagnostics: diagnosticsText(in: app)
            )
            wait(
                for: diagnostics,
                labelContaining: "lastPaneShortcutAction=\(command.action)",
                timeout: 5,
                diagnostics: diagnosticsText(in: app)
            )
        }
    }
}
#endif
