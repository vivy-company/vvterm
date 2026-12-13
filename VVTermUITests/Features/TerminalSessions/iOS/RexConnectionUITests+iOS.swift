#if os(iOS)
import XCTest

final class RexConnectionUITests: XCTestCase {
    @MainActor
    func testDirectRexReplacesStoredStatsWithTerminalAndOffersSessionBrowser() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--vvterm-ui-test-terminal-reconnect-harness", "--vvterm-ui-test-rex-route",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-hasSeenWelcome", "YES", "-iCloudSyncEnabled", "NO", "-security.fullAppLockEnabled", "NO"
        ]
        app.launch()
        defer { app.terminate() }
        let menu = app.descendants(matching: .any)["vvterm.terminal.moreMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars.segmentedControls.firstMatch.exists)
        XCTAssertFalse(app.buttons["vvterm.connectionView.files"].exists)
        XCTAssertFalse(app.buttons["vvterm.connectionView.stats"].exists)
        menu.tap()
        XCTAssertTrue(app.buttons["vvterm.terminal.browseRex"].waitForExistence(timeout: 5))
    }
}
#endif
