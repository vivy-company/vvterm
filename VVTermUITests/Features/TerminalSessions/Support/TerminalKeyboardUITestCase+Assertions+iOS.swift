#if os(iOS)
import XCTest

extension TerminalKeyboardUITestCase {
    func assertKeyboardSessionAndAccessoryVisible(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        wait(for: diagnostics, labelContaining: "softwareInputActive=true", timeout: 5, diagnostics: diagnosticsText(in: app), file: file, line: line)
        wait(for: diagnostics, labelContaining: "terminalFirstResponder=true", timeout: 5, diagnostics: diagnosticsText(in: app), file: file, line: line)
        wait(for: diagnostics, labelContaining: "keyboardVisible=true", timeout: 5, diagnostics: diagnosticsText(in: app), file: file, line: line)
        wait(for: diagnostics, labelContaining: "accessoryAttached=true", timeout: 5, diagnostics: diagnosticsText(in: app), file: file, line: line)
    }

    func assertKeyboardAndAccessoryHidden(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(
            app.keyboards.firstMatch.waitForNonExistence(timeout: 8),
            """
            Software keyboard did not hide with the accessory.
            \(diagnosticsText(in: app))
            """,
            file: file,
            line: line
        )
        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        wait(for: diagnostics, labelContaining: "keyboardVisible=false", timeout: 5, diagnostics: diagnosticsText(in: app), file: file, line: line)
        wait(for: diagnostics, labelContaining: "accessoryAttached=false", timeout: 5, diagnostics: diagnosticsText(in: app), file: file, line: line)
    }

    func assertKeyboardAndAccessoryRemainHidden(
        in app: XCUIApplication,
        duration: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        assertKeyboardAndAccessoryHidden(in: app, file: file, line: line)

        let deadline = Date().addingTimeInterval(duration)
        let keyboard = app.keyboards.firstMatch
        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        while Date() < deadline {
            if keyboard.exists || diagnostics.label.contains("keyboardVisible=true") || diagnostics.label.contains("accessoryAttached=true") {
                XCTFail(
                    """
                    Software keyboard or accessory reappeared after terminal tap.
                    \(diagnosticsText(in: app))
                    """,
                    file: file,
                    line: line
                )
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    func assertTerminalViewportValid(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let metrics = diagnosticMetrics(in: app)
        let diagnostics = diagnosticsText(in: app)
        XCTAssertGreaterThan(
            metrics["visibleTerminalHeight"] ?? 0,
            0,
            diagnostics,
            file: file,
            line: line
        )
        XCTAssertGreaterThan(metrics["gridCols"] ?? 0, 0, diagnostics, file: file, line: line)
        XCTAssertGreaterThan(metrics["gridRows"] ?? 0, 0, diagnostics, file: file, line: line)
    }

    func waitForMouseClickCounts(
        presses: Double,
        releases: Double,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        waitForDiagnosticMetrics(in: app, file: file, line: line) { metrics in
            metrics["primaryMousePresses"] == presses
                && metrics["primaryMouseReleases"] == releases
        }
    }

    func assertMouseClickCountsRemain(
        presses: Double,
        releases: Double,
        in app: XCUIApplication,
        duration: TimeInterval = 0.6,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline {
            let metrics = diagnosticMetrics(in: app)
            XCTAssertEqual(metrics["primaryMousePresses"], presses, diagnosticsText(in: app), file: file, line: line)
            XCTAssertEqual(metrics["primaryMouseReleases"], releases, diagnosticsText(in: app), file: file, line: line)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    func waitForHardwareRepeat(
        phase: String,
        lowercaseHInputs: Double,
        uppercaseHInputs: Double,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        wait(
            for: diagnostics,
            labelContaining: "hardwareRepeatPhase=\(phase)",
            timeout: 5,
            diagnostics: diagnosticsText(in: app),
            file: file,
            line: line
        )
        waitForDiagnosticMetrics(in: app, file: file, line: line) { metrics in
            metrics["lowercaseHInputs"] == lowercaseHInputs
                && metrics["uppercaseHInputs"] == uppercaseHInputs
        }
    }

    func assertHardwareRepeatInputCountsRemain(
        lowercaseHInputs: Double,
        uppercaseHInputs: Double,
        in app: XCUIApplication,
        duration: TimeInterval = 0.6,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline {
            let metrics = diagnosticMetrics(in: app)
            XCTAssertEqual(
                metrics["lowercaseHInputs"],
                lowercaseHInputs,
                diagnosticsText(in: app),
                file: file,
                line: line
            )
            XCTAssertEqual(
                metrics["uppercaseHInputs"],
                uppercaseHInputs,
                diagnosticsText(in: app),
                file: file,
                line: line
            )
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    func wait(
        for element: XCUIElement,
        labelContaining expectedText: String,
        timeout: TimeInterval,
        diagnostics: @autoclosure () -> String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard !waitForLabel(element, containing: expectedText, timeout: timeout) else { return }
        XCTFail(
            """
            Timed out waiting for \(expectedText).
            \(diagnostics())
            """,
            file: file,
            line: line
        )
    }

    func waitForLabel(
        _ element: XCUIElement,
        containing expectedText: String,
        timeout: TimeInterval
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.label.contains(expectedText) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }

    func diagnosticsText(in app: XCUIApplication) -> String {
        let diagnostics = app.staticTexts["vvterm.keyboardTest.diagnostics"]
        guard diagnostics.exists else { return "diagnostics=<missing>" }
        return "diagnostics=\(diagnostics.label)"
    }

    @MainActor
    func terminalTouchCoordinate(in app: XCUIApplication, row: Double = 20.5) throws -> XCUICoordinate {
        // UITextInput's XCTest frame can describe the text instead of the view.
        // The left side also stays clear of this harness's control buttons.
        let left = try requiredDiagnosticMetric("terminalScreenLeft", in: app)
        let top = try requiredDiagnosticMetric("terminalScreenTop", in: app)
        let height = try requiredDiagnosticMetric("linkCellHeight", in: app)
        let visibleHeight = try requiredDiagnosticMetric("visibleTerminalHeight", in: app)
        _ = try XCTUnwrap(height > 0 && visibleHeight > height && row >= 0 ? height : nil, "Invalid terminal touch geometry")
        let scale = try terminalScreenScale(in: app)
        let y = top + min(row * height, visibleHeight - height) * scale
        let origin = app.coordinate(withNormalizedOffset: .zero)
        return origin.withOffset(CGVector(dx: left + 20 * scale - origin.screenPoint.x, dy: y - origin.screenPoint.y))
    }

    func terminalScreenScale(in app: XCUIApplication) throws -> Double {
        let screenHeight = try requiredDiagnosticMetric("terminalScreenHeight", in: app)
        let height = try requiredDiagnosticMetric("terminalHeight", in: app)
        return try XCTUnwrap(height > 0 && screenHeight > 0 ? screenHeight / height : nil)
    }

    func requiredDiagnosticMetric(
        _ name: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> Double {
        let metrics = diagnosticMetrics(in: app)
        guard let value = metrics[name] else {
            XCTFail("Missing diagnostic metric \(name). \(diagnosticsText(in: app))", file: file, line: line)
            throw DiagnosticMetricError.missing(name)
        }
        return value
    }

    struct KeyboardTransitionBaseline {
        let shows: Double
        let hides: Double
        let rebuilds: Double
    }

    func keyboardTransitionBaseline(in app: XCUIApplication) throws -> KeyboardTransitionBaseline {
        KeyboardTransitionBaseline(
            shows: try requiredDiagnosticMetric("keyboardShows", in: app),
            hides: try requiredDiagnosticMetric("keyboardHides", in: app),
            rebuilds: try requiredDiagnosticMetric("inputRebuilds", in: app)
        )
    }

    func assertSingleKeyboardRestore(
        since baseline: KeyboardTransitionBaseline,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        waitForDiagnosticMetrics(in: app, file: file, line: line) { metrics in
            metrics["keyboardShows"] == baseline.shows + 1
                && metrics["keyboardHides"] == baseline.hides
                && metrics["inputRebuilds"] == baseline.rebuilds
        }

        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            let metrics = diagnosticMetrics(in: app)
            assertTerminalOwnsVisibleKeyboard(in: app, file: file, line: line)
            XCTAssertEqual(metrics["keyboardShows"], baseline.shows + 1, diagnosticsText(in: app), file: file, line: line)
            XCTAssertEqual(metrics["keyboardHides"], baseline.hides, diagnosticsText(in: app), file: file, line: line)
            XCTAssertEqual(metrics["inputRebuilds"], baseline.rebuilds, diagnosticsText(in: app), file: file, line: line)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    func assertSingleKeyboardRepair(
        since baseline: KeyboardTransitionBaseline,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        waitForDiagnosticMetrics(in: app, file: file, line: line) { metrics in
            metrics["keyboardShows"] == baseline.shows + 1
                && metrics["keyboardHides"] == baseline.hides
                && metrics["inputRebuilds"] == baseline.rebuilds + 1
        }

        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            let metrics = diagnosticMetrics(in: app)
            assertTerminalOwnsVisibleKeyboard(in: app, file: file, line: line)
            XCTAssertEqual(metrics["keyboardShows"], baseline.shows + 1, diagnosticsText(in: app), file: file, line: line)
            XCTAssertEqual(metrics["keyboardHides"], baseline.hides, diagnosticsText(in: app), file: file, line: line)
            XCTAssertEqual(metrics["inputRebuilds"], baseline.rebuilds + 1, diagnosticsText(in: app), file: file, line: line)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    func assertKeyboardStateStable(
        since baseline: KeyboardTransitionBaseline,
        in app: XCUIApplication,
        duration: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline {
            let metrics = diagnosticMetrics(in: app)
            assertTerminalOwnsVisibleKeyboard(in: app, file: file, line: line)
            XCTAssertEqual(metrics["keyboardShows"], baseline.shows, diagnosticsText(in: app), file: file, line: line)
            XCTAssertEqual(metrics["keyboardHides"], baseline.hides, diagnosticsText(in: app), file: file, line: line)
            XCTAssertEqual(metrics["inputRebuilds"], baseline.rebuilds, diagnosticsText(in: app), file: file, line: line)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    func assertTerminalOwnsVisibleKeyboard(
        in app: XCUIApplication,
        file: StaticString,
        line: UInt
    ) {
        let diagnostics = diagnosticsText(in: app)
        XCTAssertTrue(app.keyboards.firstMatch.exists, diagnostics, file: file, line: line)
        for expected in [
            "keyboardVisible=true",
            "accessoryAttached=true",
            "accessorySuppressed=false",
            "imeProxyFirstResponder=true",
        ] {
            XCTAssertTrue(diagnostics.contains(expected), diagnostics, file: file, line: line)
        }
    }

    func waitForDiagnosticMetrics(
        in app: XCUIApplication,
        timeout: TimeInterval = 8,
        file: StaticString = #filePath,
        line: UInt = #line,
        predicate: ([String: Double]) -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate(diagnosticMetrics(in: app)) {
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail("Timed out waiting for terminal geometry. \(diagnosticsText(in: app))", file: file, line: line)
    }

    func diagnosticMetrics(in app: XCUIApplication) -> [String: Double] {
        let label = app.staticTexts["vvterm.keyboardTest.diagnostics"].label
        return label.split(separator: " ").reduce(into: [:]) { result, token in
            let parts = token.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, let value = Double(parts[1]) else { return }
            result[String(parts[0])] = value
        }
    }

    func diagnosticMetric(
        _ name: String,
        in app: XCUIApplication
    ) throws -> Double {
        guard let value = diagnosticMetrics(in: app)[name] else {
            throw DiagnosticMetricError.missing(name)
        }
        return value
    }

    enum DiagnosticMetricError: Error {
        case missing(String)
    }
}
#endif
