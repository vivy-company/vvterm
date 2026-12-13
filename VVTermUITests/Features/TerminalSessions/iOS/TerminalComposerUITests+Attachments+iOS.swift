#if os(iOS)
import XCTest
import UIKit

extension TerminalComposerUITests {
    @MainActor
    func testNativeAttachmentMenuKeepsKeyboardAndDismissesWithoutChangingDraft() {
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        app.buttons["vvterm.composer.attach"].tap()
        let files = app.buttons["vvterm.attachments.files"]
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        let paste = app.buttons["vvterm.attachments.paste"]
        XCTAssertTrue(paste.isHittable)
        XCTAssertLessThanOrEqual(paste.frame.maxY, app.buttons["vvterm.composer.record"].frame.maxY + 20)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Native attachment menu"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.35)).tap()
        XCTAssertFalse(files.exists)
        XCTAssertEqual(app.staticTexts["composer.test.bytes"].label, "")
    }

    @MainActor
    func testComposerIsHiddenUntilConnectedAndKeepsDraftAcrossReconnect() {
        let app = launch()
        app.buttons["Disconnect"].tap()
        app.buttons["vvterm.composer.toggle"].tap()
        let editor = app.textViews["vvterm.composer.text"]
        XCTAssertFalse(editor.exists)
        XCTAssertFalse(app.buttons["vvterm.composer.attach"].exists)
        app.buttons["Reconnect"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeText("keep this draft")
        app.buttons["Disconnect"].tap()
        XCTAssertFalse(editor.exists)
        app.buttons["Reconnect"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "keep this draft")
        XCTAssertEqual(app.staticTexts["composer.test.bytes"].label, "")
    }

    @MainActor
    func testChatDraftStaysAboveKeyboardAfterAppSwitch() {
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        let editor = app.textViews["vvterm.composer.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("keep after app switch")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(editor.isHittable)
        XCTAssertLessThanOrEqual(editor.frame.maxY, app.keyboards.firstMatch.frame.minY)
        XCTAssertEqual(editor.value as? String, "keep after app switch")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Chat input bottom spacing"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testRecordingAndProcessingKeepKeyboardPosition() {
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let top = keyboard.frame.minY
        app.buttons["composer.test.voice-state"].tap()
        XCTAssertTrue(app.buttons["vvterm.composer.stop-recording"].waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.exists)
        XCTAssertEqual(keyboard.frame.minY, top, accuracy: 1)
        let recording = XCTAttachment(screenshot: app.screenshot())
        recording.name = "Recording keeps keyboard in place"
        recording.lifetime = .keepAlways
        add(recording)
        app.buttons["composer.test.voice-state"].tap()
        XCTAssertTrue(app.staticTexts["Transcribing audio"].waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.exists)
        XCTAssertEqual(keyboard.frame.minY, top, accuracy: 1)
        app.buttons["composer.test.voice-state"].tap()
        app.textViews["vvterm.composer.text"].typeText("editable again")
        XCTAssertEqual(app.textViews["vvterm.composer.text"].value as? String, "editable again")
    }

    @MainActor
    func testFindHidesComposerAndDisconnectDismissesKeyboard() {
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        let editor = app.textViews["vvterm.composer.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeText("saved draft")
        app.buttons["Find"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: editor)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "saved draft")
        app.buttons["Disconnect"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.keyboards.firstMatch)
        waitForExpectations(timeout: 5)
    }

    @MainActor
    func testHoldOnWaveformRecordsUntilStopWithoutClosingKeyboard() {
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        let record = app.buttons["vvterm.composer.record"]
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.tap()
        let top = app.keyboards.firstMatch.frame.minY
        record.press(forDuration: 1.5)
        XCTAssertEqual(app.staticTexts["composer.test.recording-focus"].label, "Recording kept editor")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertEqual(app.keyboards.firstMatch.frame.minY, top, accuracy: 1)
        let stop = app.buttons["vvterm.composer.stop-recording"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "Lifting the finger must keep recording active")
        XCTAssertEqual(app.textViews["vvterm.composer.text"].value as? String, "")
        stop.tap()
        XCTAssertEqual(app.textViews["vvterm.composer.text"].value as? String, "Voice draft")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertEqual(app.keyboards.firstMatch.frame.minY, top, accuracy: 1)
        XCTAssertEqual(app.staticTexts["composer.test.bytes"].label, "")
    }

    @MainActor
    func testUploadProgressStaysOnAttachmentWithStableSendButton() {
        let app = launch(arguments: ["--composer-slow-upload"])
        app.buttons["vvterm.composer.toggle"].tap()
        app.buttons["composer.test.add"].tap()
        let progress = app.activityIndicators["vvterm.attachment.upload.one.png"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        let preview = app.images["vvterm.attachment.preview.one.png"]
        XCTAssertTrue(preview.frame.contains(progress.frame))
        let send = app.buttons["vvterm.composer.send"]
        XCTAssertTrue(send.exists)
        XCTAssertFalse(send.isEnabled)
        XCTAssertFalse(send.frame.intersects(progress.frame))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Upload progress on attachment"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["Finish uploads"].tap()
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: send)
        waitForExpectations(timeout: 8)
        XCTAssertFalse(progress.exists)
        XCTAssertEqual(app.staticTexts["composer.test.sent"].label, "No input sent")
    }

    @MainActor
    func testCameraReturnsToChatAndNormalInput() {
        let app = launch()
        for chat in [false, true] {
            if chat { app.buttons["vvterm.composer.toggle"].tap() }
            let attach = app.buttons[chat ? "vvterm.composer.attach" : "vvterm.keyboard.accessory.attachments"]
            XCTAssertTrue(attach.waitForExistence(timeout: 5))
            attach.tap()
            let camera = app.buttons["vvterm.attachments.camera"]
            XCTAssertTrue(camera.waitForExistence(timeout: 5))
            camera.tap()
            XCTAssertTrue(app.buttons["PhotoCapture"].waitForExistence(timeout: 5))
            app.buttons["DismissImagePickerButton"].tap()
            XCTAssertTrue(attach.waitForExistence(timeout: 5))
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["composer.test.sent"].label, "No input sent")
        }
    }

    @MainActor
    func testClosingServerReleasesComposerKeyboard() {
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.keyboards.firstMatch)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.textViews["vvterm.composer.text"].exists)
    }

    @MainActor
    func selectedText(in app: XCUIApplication) -> String {
        let diagnostic = app.staticTexts["composer.test.content"].label
        return diagnostic.components(separatedBy: "selection=").last?
            .components(separatedBy: " terminalInput=").first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    @MainActor
    func contentPoint(in app: XCUIApplication, row: Double) throws -> XCUICoordinate {
        app.buttons["Read selection"].tap()
        let diagnostic = app.staticTexts["composer.test.content"].label
        func metric(_ name: String) throws -> Double {
            let token = diagnostic.split(separator: " ").first { $0.hasPrefix(name + "=") }
            return try XCTUnwrap(token?.split(separator: "=").last.flatMap { Double($0) })
        }
        let height = try metric("cellHeight")
        let width = try metric("cellWidth")
        XCTAssertGreaterThan(height, 0)
        return app.otherElements["composer.test.terminal"].coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: width * 5.5, dy: height * row))
    }

    @MainActor
    func launch(arguments: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.terminate()
        let inputModeArguments = arguments.contains("-terminalInputMode") ? [] : ["-terminalInputMode", "direct"]
        app.launchArguments = ["--vvterm-ui-test-composer", "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-AppleInterfaceStyle", "Dark"] + inputModeArguments + arguments
        app.launch()
        // Installation can start the regular app before XCUITest supplies its arguments.
        // Restart only when the server list mounted instead of the test harness.
        if !app.buttons["vvterm.composer.toggle"].waitForExistence(timeout: 5),
           app.buttons["vvterm.serverList.settings"].exists {
            app.terminate()
            app.launch()
        }
        XCTAssertTrue(app.buttons["vvterm.composer.toggle"].waitForExistence(timeout: 10))
        return app
    }
}
#endif
