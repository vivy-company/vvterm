#if os(iOS)
import XCTest

extension TerminalFloatingInputControlUITests {
    @MainActor
    func launchFloatingControlHarness(
        arguments: [String] = []
    ) -> XCUIApplication {
        let app = launchKeyboardHarness(
            simulatesKeyboardFrames: true,
            floatingControlArguments: arguments
        )
        let terminal = waitForTerminal(in: app)
        terminal.tap()
        app.buttons["vvterm.keyboardTest.geometry.docked"].tap()
        app.buttons["vvterm.keyboardTest.hideViaToolbar"].tap()
        wait(
            for: app.staticTexts["vvterm.keyboardTest.diagnostics"],
            labelContaining: "userHidden=true",
            timeout: 5,
            diagnostics: diagnosticsText(in: app)
        )
        return app
    }

    func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return condition()
    }

    @MainActor
    func diagnosticInteger(named name: String, in element: XCUIElement) -> Int {
        let prefix = "\(name)="
        guard let token = element.label.split(separator: " ").first(where: {
            $0.hasPrefix(prefix)
        }) else {
            return 0
        }
        return Int(token.dropFirst(prefix.count)) ?? 0
    }

    func assertSameMainButtonFrame(
        _ frame: CGRect,
        as expectedFrame: CGRect,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(frame.midX, expectedFrame.midX, accuracy: 1, file: file, line: line)
        XCTAssertEqual(frame.midY, expectedFrame.midY, accuracy: 1, file: file, line: line)
        XCTAssertEqual(frame.width, expectedFrame.width, accuracy: 1, file: file, line: line)
        XCTAssertEqual(frame.height, expectedFrame.height, accuracy: 1, file: file, line: line)
    }
}
#endif
