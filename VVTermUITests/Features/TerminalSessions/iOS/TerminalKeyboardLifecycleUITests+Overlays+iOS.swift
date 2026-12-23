#if os(iOS)
import XCTest

extension TerminalKeyboardLifecycleUITests {
    @MainActor
    func testTemporarySystemOverlayPreservesResponderAndAccessoryWhileTyping() throws {
        let app = launchKeyboardHarness(simulatesKeyboardFrames: true)
        let terminal = waitForTerminal(in: app)
        terminal.tap()
        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        app.buttons["vvterm.keyboardTest.geometry.docked"].tap()
        wait(
            for: diagnostics,
            labelContaining: "keyboardPresentation=docked",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "accessoryAttached=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        let baseline = try keyboardTransitionBaseline(in: app)

        app.buttons["vvterm.keyboardTest.scene.inactive"].tap()
        wait(
            for: diagnostics,
            labelContaining: "reconnect=inactive",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "accessorySuppressed=false",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "accessoryAttached=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )

        app.buttons["vvterm.keyboardTest.scene.active"].tap()
        wait(
            for: diagnostics,
            labelContaining: "reconnect=connected",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "keyboardPresentation=docked",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        XCTAssertEqual(try requiredDiagnosticMetric("inputRebuilds", in: app), baseline.rebuilds)
        XCTAssertEqual(try requiredDiagnosticMetric("keyboardHides", in: app), baseline.hides)
        app.buttons["vvterm.keyboardTest.geometry.floating"].tap()
        wait(
            for: diagnostics,
            labelContaining: "accessorySuppressed=false",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "accessoryAttached=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )

        terminal.typeText("x")
        wait(
            for: diagnostics,
            labelContaining: "inputHex=78",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
    }

    @MainActor
    func testTemporarySystemOverlayPreservesUserHiddenKeyboardIntent() throws {
        let app = launchKeyboardHarness(simulatesKeyboardFrames: true)
        let terminal = waitForTerminal(in: app)
        terminal.tap()
        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        app.buttons["vvterm.keyboardTest.geometry.docked"].tap()
        wait(
            for: diagnostics,
            labelContaining: "keyboardVisible=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )

        app.buttons["vvterm.keyboardTest.hideViaToolbar"].tap()
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        assertKeyboardAndAccessoryHidden(in: app)

        let baseline = try keyboardTransitionBaseline(in: app)
        app.buttons["vvterm.keyboardTest.scene.inactive"].tap()
        wait(
            for: diagnostics,
            labelContaining: "reconnect=inactive",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        assertKeyboardAndAccessoryRemainHidden(in: app)

        app.buttons["vvterm.keyboardTest.scene.active"].tap()
        wait(
            for: diagnostics,
            labelContaining: "reconnect=connected",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        assertKeyboardAndAccessoryRemainHidden(in: app)
        XCTAssertEqual(try requiredDiagnosticMetric("inputRebuilds", in: app), baseline.rebuilds)
        XCTAssertEqual(try requiredDiagnosticMetric("keyboardShows", in: app), baseline.shows)
    }

    @MainActor
    func testCrossAppFocusTransferReleasesResponderWithoutRebuild() throws {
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
        let dockedButton = app.buttons["vvterm.keyboardTest.geometry.docked"]
        XCTAssertTrue(dockedButton.waitForExistence(timeout: 5), diagnosticsText(in: app))
        dockedButton.tap()
        wait(
            for: diagnostics,
            labelContaining: "sizePreserved=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        let transferButton = app.buttons["vvterm.keyboardTest.window.notKey"]
        XCTAssertTrue(transferButton.waitForExistence(timeout: 5), diagnosticsText(in: app))
        let gridRows = try requiredDiagnosticMetric("gridRows", in: app)
        let rebuildCount = try requiredDiagnosticMetric("inputRebuilds", in: app)
        transferButton.tap()
        wait(
            for: diagnostics,
            labelContaining: "reconnect=inactive",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=false",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "imeProxyFirstResponder=false",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "coordinatorKeyboardVisible=false",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "accessoryAttached=false",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        // The size preference remains enabled while another window has focus.
        XCTAssertEqual(try requiredDiagnosticMetric("gridRows", in: app), gridRows, diagnosticsText(in: app))

        let returnButton = app.buttons["vvterm.keyboardTest.window.key"]
        XCTAssertTrue(returnButton.waitForExistence(timeout: 5), diagnosticsText(in: app))
        returnButton.tap()
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        app.buttons["vvterm.keyboardTest.geometry.floating"].tap()
        wait(
            for: diagnostics,
            labelContaining: "accessorySuppressed=false",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "accessoryAttached=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        XCTAssertEqual(
            try requiredDiagnosticMetric("inputRebuilds", in: app),
            rebuildCount,
            diagnosticsText(in: app)
        )

        terminal.typeText("x")
        wait(
            for: diagnostics,
            labelContaining: "inputHex=78",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
    }

    @MainActor
    func testSameScreenForeignKeyboardDoesNotReclaimTerminalAccessory() {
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

        app.buttons["vvterm.keyboardTest.geometry.docked"].tap()
        wait(
            for: diagnostics,
            labelContaining: "keyboardPresentation=docked",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "accessorySuppressed=false",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )

        app.buttons["vvterm.keyboardTest.geometry.foreignDocked"].tap()
        wait(
            for: diagnostics,
            labelContaining: "foreignKeyboardFrames=1",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=false",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "accessorySuppressed=false",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        wait(
            for: diagnostics,
            labelContaining: "accessoryAttached=false",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )

        app.buttons["vvterm.keyboardTest.window.key"].tap()
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        terminal.typeText("x")
        wait(
            for: diagnostics,
            labelContaining: "inputHex=78",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
    }

    @MainActor
    func testRepeatedTerminalReconstructionKeepsRenderingAndInputResponsive() throws {
        let app = launchKeyboardHarness()
        var terminal = waitForTerminal(in: app)
        terminal.tap()
        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )

        for _ in 0..<12 {
            app.buttons["vvterm.keyboardTest.mode.other"].tap()
            XCTAssertTrue(
                app.buttons["vvterm.keyboardTest.nonTerminalSurface"].waitForExistence(timeout: 3),
                diagnosticsText(in: app)
            )

            app.buttons["vvterm.keyboardTest.mode.terminal"].tap()
            terminal = waitForTerminal(in: app)
        }

        terminal.tap()
        wait(
            for: diagnostics,
            labelContaining: "softwareInputActive=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        terminal.typeText("x")
        wait(
            for: diagnostics,
            labelContaining: "inputHex=78",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
    }
}
#endif
