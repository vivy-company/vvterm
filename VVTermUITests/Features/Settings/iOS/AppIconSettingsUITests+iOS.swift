#if os(iOS)
import XCTest

final class AppIconSettingsUITests: XCTestCase {
    @MainActor
    func testSwitchToClassicAndRestoreDraft() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
            "-hasSeenWelcome", "YES",
            "-appearanceMode", "dark",
            "-iCloudSyncEnabled", "NO",
            "-security.privacyModeEnabled", "NO",
            "-security.fullAppLockEnabled", "NO",
            "-security.lockOnBackground", "NO",
        ]
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let confirmation = system.alerts.firstMatch.buttons["OK"]
        app.launch()
        for identifier in [
            "vvterm.serverList.settings",
            "vvterm.settings.route.appearanceAndLanguage",
            "vvterm.settings.appIcon",
        ] {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            button.tap()
        }

        let draft = app.buttons["vvterm.appIcon.Draft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        let preview = app.segmentedControls["vvterm.appIcon.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        let initialSelection = draft.isSelected
        for style in ["Dark", "Tinted", "Light"] {
            let option = preview.buttons[style]
            option.tap()
            XCTAssertTrue(option.isSelected)
            XCTAssertEqual(draft.isSelected, initialSelection)
        }
        let classic = app.buttons["vvterm.appIcon.Classic"]
        for button in [draft, classic, draft] where !button.isSelected {
            button.tap()
            if confirmation.waitForExistence(timeout: 5) {
                confirmation.tap()
            }
            XCTAssertTrue(button.wait(for: \.isSelected, toEqual: true, timeout: 5))
        }

        for name in ["Blueprint", "Classic"] {
            XCTAssertTrue(app.buttons["vvterm.appIcon.\(name)"].isHittable)
        }
        let glacier = app.buttons["vvterm.appIcon.Glacier"]
        for _ in 0..<4 {
            if glacier.exists && glacier.isHittable { break }
            app.swipeUp()
        }
        for name in ["Phase", "Rain", "Echo", "Duo", "Glacier"] {
            XCTAssertTrue(app.buttons["vvterm.appIcon.\(name)"].isHittable)
        }
        XCTAssertTrue(preview.buttons["Light"].isHittable)
        let duo = app.buttons["vvterm.appIcon.Duo"]
        XCTAssertTrue(duo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        duo.tap()
        XCTAssertTrue(app.staticTexts["Upgrade to Pro"].waitForExistence(timeout: 5))
        XCTAssertFalse(confirmation.exists)
    }
}
#endif
