#if os(iOS)
import XCTest

final class ServerWidgetFlowUITests: XCTestCase {
    @MainActor
    func testWidgetOpensStatsWithoutCreatingTerminal() throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("Opening a URL requires iOS 16.4.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--vvterm-ui-test-terminal-reconnect-harness", "--vvterm-ui-test-server-navigation",
            "--vvterm-ui-test-widget-route", "-hasSeenWelcome", "YES", "-iCloudSyncEnabled", "NO",
            "-security.fullAppLockEnabled", "NO", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launch()
        defer { app.terminate() }
        let id = "D3A03FD5-453E-43AC-8BB5-838E5D5D1990"
        XCTAssertTrue(app.buttons["vvterm.navigationTest.toggleServerMetadata"].waitForExistence(timeout: 12))
        let diagnostics = app.staticTexts["vvterm.reconnectTest.diagnostics"]
        let stats = app.descendants(matching: .any)["vvterm.stats.card.cpu"]
        for _ in 0..<2 {
            XCUIDevice.shared.press(.home)
            app.open(try XCTUnwrap(URL(string: "vvterm-widget://stats/\(id)")))
            XCTAssertTrue(stats.waitForExistence(timeout: 8))
            XCTAssertTrue(diagnostics.label.contains("pane=missing"))
        }
        app.open(try XCTUnwrap(URL(string: "vvterm-widget://terminal/\(UUID().uuidString)")))
        XCTAssertTrue(app.alerts["Server no longer exists."].waitForExistence(timeout: 5))
        app.alerts.buttons["OK"].tap()
        app.open(try XCTUnwrap(URL(string: "vvterm-widget://pro")))
        XCTAssertTrue(app.buttons["Restore Purchases"].waitForExistence(timeout: 8))
    }
}
#endif
