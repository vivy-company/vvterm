#if os(iOS)
import XCTest

extension TerminalFloatingInputControlUITests {
    @MainActor
    func testEdgeTabCanMoveVerticallyAndDragBackIntoView() {
        let app = launchFloatingControlHarness()
        let control = app.descendants(matching: .any)[
            "vvterm.terminal.floatingInputControl"
        ]
        let voice = app.buttons["vvterm.terminal.floating.voiceInput"]
        XCTAssertTrue(control.waitForExistence(timeout: 5))

        voice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(
                forDuration: 0.2,
                thenDragTo: app.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.001, dy: 0.45)
                )
            )

        let edgeHandle = app.buttons["vvterm.terminal.floating.edgeHandle"]
        XCTAssertTrue(edgeHandle.waitForExistence(timeout: 5))
        let initialMidY = edgeHandle.frame.midY
        edgeHandle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(
                forDuration: 0.1,
                thenDragTo: app.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.02, dy: 0.72)
                )
            )

        XCTAssertTrue(edgeHandle.waitForExistence(timeout: 5))
        XCTAssertTrue(
            waitUntil { edgeHandle.frame.midY > initialMidY + 60 },
            "The edge tab did not keep its new vertical position."
        )
        XCTAssertTrue(control.waitForNonExistence(timeout: 1))

        edgeHandle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(
                forDuration: 0.1,
                thenDragTo: app.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.3, dy: 0.62)
                )
            )

        XCTAssertTrue(control.waitForExistence(timeout: 5))
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        XCTAssertTrue(edgeHandle.waitForNonExistence(timeout: 5))
        XCTAssertGreaterThan(control.frame.midX, app.frame.minX + 45)
    }

    @MainActor
    func testRecordingControlMovesButCannotBeHiddenAtSide() {
        let app = launchFloatingControlHarness()
        let voice = app.buttons["vvterm.terminal.floating.voiceInput"]
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        voice.tap()

        let stop = app.buttons["vvterm.terminal.floating.stopVoice"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        let initialMidX = stop.frame.midX
        stop.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(
                forDuration: 0.2,
                thenDragTo: app.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.001, dy: 0.55)
                )
            )

        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        XCTAssertTrue(
            waitUntil { stop.frame.midX < initialMidX - 40 },
            "The recording control did not move."
        )
        XCTAssertFalse(app.buttons["vvterm.terminal.floating.edgeHandle"].exists)
    }

    @MainActor
    func testTranscribingControlMovesButCannotBeHiddenAtSide() {
        let app = launchFloatingControlHarness(
            arguments: ["--vvterm-ui-test-floating-slow-transcription"]
        )
        let voice = app.buttons["vvterm.terminal.floating.voiceInput"]
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        voice.tap()

        let stop = app.buttons["vvterm.terminal.floating.stopVoice"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        stop.tap()

        let progress = app.buttons["vvterm.terminal.floating.voiceProgress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        let initialMidX = progress.frame.midX
        progress.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(
                forDuration: 0.2,
                thenDragTo: app.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)
                )
            )

        XCTAssertTrue(
            waitUntil { progress.exists && progress.frame.midX < initialMidX - 40 },
            "The transcribing control did not move."
        )
        XCTAssertFalse(app.buttons["vvterm.terminal.floating.edgeHandle"].exists)
    }

    @MainActor
    func testPrimaryControlCanReachBottomRightScreenCorner() {
        let app = launchFloatingControlHarness(
            arguments: [
                "--vvterm-ui-test-floating-style-radial",
                "--vvterm-ui-test-floating-bottom-right",
            ]
        )
        let voice = app.buttons["vvterm.terminal.floating.voiceInput"]
        XCTAssertTrue(voice.waitForExistence(timeout: 5))

        XCTAssertEqual(app.frame.maxX - voice.frame.maxX, 24, accuracy: 1)
        XCTAssertEqual(app.frame.maxY - voice.frame.maxY, 24, accuracy: 1)

        let secondaryActions = [
            app.buttons["vvterm.terminal.floating.keyboard"],
            app.buttons["vvterm.terminal.floating.system.escape"],
            app.buttons["vvterm.terminal.floating.system.tab"],
        ]
        for action in secondaryActions {
            XCTAssertTrue(action.exists)
            XCTAssertTrue(app.frame.contains(action.frame))
        }
    }

    @MainActor
    func testOffFreeFallbackAndProRadialStyles() {
        let offApp = launchFloatingControlHarness(
            arguments: ["--vvterm-ui-test-floating-style-off"]
        )
        XCTAssertTrue(
            offApp.descendants(matching: .any)[
                "vvterm.terminal.floatingInputControl"
            ].waitForNonExistence(timeout: 2)
        )

        let freeApp = launchFloatingControlHarness(
            arguments: [
                "--vvterm-ui-test-floating-style-radial",
                "--vvterm-ui-test-floating-free",
            ]
        )
        let freeControl = freeApp.descendants(matching: .any)[
            "vvterm.terminal.floatingInputControl"
        ]
        XCTAssertTrue(freeControl.waitForExistence(timeout: 5))
        XCTAssertEqual(freeControl.value as? String, "Compact Buttons")
        XCTAssertTrue(
            freeApp.buttons["vvterm.terminal.floating.system.backspace"].exists
        )
        XCTAssertTrue(
            freeApp.buttons["vvterm.terminal.floating.system.escape"].exists
        )
        XCTAssertTrue(freeApp.buttons["vvterm.terminal.floating.keyboard"].exists)
        XCTAssertFalse(
            freeApp.buttons["vvterm.terminal.floating.system.tab"].exists
        )

        let proApp = launchFloatingControlHarness(
            arguments: ["--vvterm-ui-test-floating-style-radial"]
        )
        let proControl = proApp.descendants(matching: .any)[
            "vvterm.terminal.floatingInputControl"
        ]
        XCTAssertTrue(proControl.waitForExistence(timeout: 5))
        XCTAssertEqual(proControl.value as? String, "Radial Control")

        let escape = proApp.buttons["vvterm.terminal.floating.system.escape"]
        XCTAssertTrue(escape.waitForExistence(timeout: 5))
        let voice = proApp.buttons["vvterm.terminal.floating.voiceInput"]
        let keyboard = proApp.buttons["vvterm.terminal.floating.keyboard"]
        let tab = proApp.buttons["vvterm.terminal.floating.system.tab"]
        XCTAssertTrue(voice.exists)
        XCTAssertTrue(keyboard.exists)
        XCTAssertTrue(tab.exists)
        XCTAssertGreaterThan(voice.frame.width, escape.frame.width * 1.4)
        for action in [keyboard, escape, tab] {
            XCTAssertTrue(
                proApp.frame.contains(action.frame),
                "Radial action left the screen: \(action.identifier), \(action.frame)."
            )
        }
        escape.tap()
        wait(
            for: proApp.staticTexts["vvterm.keyboardTest.diagnostics"],
            labelContaining: "inputHex=1b",
            timeout: 5,
            diagnostics: diagnosticsText(in: proApp)
        )
    }

    @MainActor
    func testRadialControlShowsSixSystemActionsAroundPrimaryAction() {
        let app = launchFloatingControlHarness(
            arguments: [
                "--vvterm-ui-test-floating-style-radial",
                "--vvterm-ui-test-floating-many-actions",
            ]
        )
        let voice = app.buttons["vvterm.terminal.floating.voiceInput"]
        XCTAssertTrue(voice.waitForExistence(timeout: 5))

        voice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(
                forDuration: 0.2,
                thenDragTo: app.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)
                )
            )
        XCTAssertTrue(
            waitUntil {
                abs(voice.frame.midX - app.frame.midX) < 20
                    && abs(voice.frame.midY - app.frame.midY) < 20
            },
            "The main Radial button did not move to open space. "
                + "Button: \(voice.frame), screen: \(app.frame)."
        )
        XCTAssertFalse(app.buttons["vvterm.terminal.floating.stopVoice"].exists)

        let actionIDs = [
            "backspace",
            "escape",
            "tab",
            "arrowUp",
            "arrowDown",
            "arrowLeft",
        ]
        for actionID in actionIDs {
            XCTAssertTrue(
                app.buttons["vvterm.terminal.floating.system.\(actionID)"].exists,
                "Missing radial action: \(actionID)"
            )
        }
        XCTAssertTrue(app.buttons["vvterm.terminal.floating.keyboard"].exists)

        let systemFrames = actionIDs.map {
            app.buttons["vvterm.terminal.floating.system.\($0)"].frame
        }
        XCTAssertTrue(systemFrames.contains { $0.midX < voice.frame.midX })
        XCTAssertTrue(systemFrames.contains { $0.midX > voice.frame.midX })
        XCTAssertTrue(systemFrames.contains { $0.midY < voice.frame.midY })
        XCTAssertTrue(systemFrames.contains { $0.midY > voice.frame.midY })
    }

    @MainActor
    func testRadialMainMovesNearSideWhileEveryActionStaysVisible() {
        let app = launchFloatingControlHarness(
            arguments: [
                "--vvterm-ui-test-floating-style-radial",
                "--vvterm-ui-test-floating-many-actions",
            ]
        )
        let voice = app.buttons["vvterm.terminal.floating.voiceInput"]
        XCTAssertTrue(voice.waitForExistence(timeout: 5))

        voice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(
                forDuration: 0.2,
                thenDragTo: app.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.14, dy: 0.35)
                )
            )

        XCTAssertTrue(
            waitUntil { voice.frame.midX < app.frame.minX + 80 },
            "The main Radial button did not reach the side. "
                + "Button: \(voice.frame), screen: \(app.frame)."
        )
        XCTAssertFalse(app.buttons["vvterm.terminal.floating.stopVoice"].exists)

        let actionIDs = [
            "vvterm.terminal.floating.keyboard",
            "vvterm.terminal.floating.system.backspace",
            "vvterm.terminal.floating.system.escape",
            "vvterm.terminal.floating.system.tab",
            "vvterm.terminal.floating.system.arrowUp",
            "vvterm.terminal.floating.system.arrowDown",
            "vvterm.terminal.floating.system.arrowLeft",
        ]
        for actionID in actionIDs {
            let action = app.buttons[actionID]
            XCTAssertTrue(action.exists, "Missing Radial action: \(actionID)")
            XCTAssertTrue(
                app.frame.contains(action.frame),
                "Radial action left the screen: \(actionID), \(action.frame)."
            )
        }
    }

    @MainActor
    func testSecondarySystemActionRepeatsWhenHeldInsideDraggableGroup() {
        let app = launchFloatingControlHarness(
            arguments: [
                "--vvterm-ui-test-floating-style-radial",
                "--vvterm-ui-test-floating-many-actions",
            ]
        )
        let backspace = app.buttons["vvterm.terminal.floating.system.backspace"]
        let voice = app.buttons["vvterm.terminal.floating.voiceInput"]
        XCTAssertTrue(backspace.waitForExistence(timeout: 5))
        XCTAssertTrue(voice.exists)
        XCTAssertGreaterThan(voice.frame.width, backspace.frame.width * 1.4)

        backspace.press(forDuration: 0.65)

        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        XCTAssertTrue(
            waitUntil {
                diagnosticInteger(named: "backspaceInputs", in: diagnostics) >= 2
            },
            "Holding Backspace did not repeat. Diagnostics: \(diagnostics.label)"
        )
    }

    @MainActor
    func testPrimarySystemActionStillRepeatsWhenHeld() {
        let app = launchFloatingControlHarness(
            arguments: [
                "--vvterm-ui-test-floating-style-radial",
                "--vvterm-ui-test-floating-primary-backspace",
            ]
        )
        let backspace = app.buttons["vvterm.terminal.floating.system.backspace"]
        XCTAssertTrue(backspace.waitForExistence(timeout: 5))

        backspace.press(forDuration: 0.65)

        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        XCTAssertTrue(
            waitUntil {
                diagnosticInteger(named: "backspaceInputs", in: diagnostics) >= 2
            },
            "Holding the primary Backspace action did not repeat. Diagnostics: "
                + diagnostics.label
        )
    }
}
#endif
