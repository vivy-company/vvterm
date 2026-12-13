#if os(iOS)
import XCTest
import UIKit

extension TerminalComposerUITests {
    @MainActor
    func testKeyboardMenuTogglesChatFocus() {
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        let editor = app.textViews["vvterm.composer.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.buttons["composer.test.menu"].tap()
        app.buttons["Keyboard"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.keyboards.firstMatch)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(editor.isHittable)
        app.buttons["composer.test.menu"].tap()
        app.buttons["Keyboard"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText("from menu")
        XCTAssertEqual(editor.value as? String, "from menu")
    }

    @MainActor
    func testNativeIPadDismissKeepsChatDraftAndRestoresOnTap() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Native dismiss button requires iPad") }
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        let editor = app.textViews["vvterm.composer.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeText("keep draft")
        let keyboard = app.keyboards.firstMatch
        if keyboard.frame.width < app.frame.width * 0.8 {
            keyboard.pinch(withScale: 3, velocity: 2)
        }
        let dismiss = keyboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label ==[c] %@", "Hide keyboard")).firstMatch
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5), app.debugDescription)
        dismiss.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.keyboards.firstMatch)
        waitForExpectations(timeout: 5)
        // A scene round trip must preserve native dismissal and the draft.
        sleep(2)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "keep draft")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText(" again")
        XCTAssertEqual(editor.value as? String, "keep draft again")
    }

    @MainActor
    func testTerminalTapDismissesChatKeyboardAndEditorTapRestoresIt() {
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        let editor = app.textViews["vvterm.composer.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeText("keep draft")
        let terminal = app.otherElements["composer.test.terminal"]
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let dismissed = XCTAttachment(screenshot: app.screenshot())
        dismissed.name = "Chat after terminal tap"
        dismissed.lifetime = .keepAlways
        add(dismissed)
        XCTAssertEqual(app.staticTexts["composer.test.terminal-touch"].label, "focusTap=true hidden=true responder=none", app.debugDescription)
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.keyboards.firstMatch)
        waitForExpectations(timeout: 5)
        XCTAssertLessThanOrEqual(app.frame.maxY - app.buttons["vvterm.composer.send"].frame.maxY, 21)
        XCTAssertTrue(editor.isHittable)
        XCTAssertEqual(editor.value as? String, "keep draft")
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        // UITextView's default accessibility tap point is at the start of the text.
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText(" again")
        XCTAssertEqual(editor.value as? String, "keep draft again")
        XCTAssertEqual(app.staticTexts["composer.test.bytes"].label, "")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Chat focus restored"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testChatDraftAttachmentsRemovalAndSend() {
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        let editor = app.textViews["vvterm.composer.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        XCTAssertLessThanOrEqual(editor.frame.height, 42)
        XCTAssertFalse(app.buttons["vvterm.composer.close"].exists)
        let compactHeight = editor.frame.height
        editor.typeText("review\nthese")
        XCTAssertGreaterThan(editor.frame.height, compactHeight)
        XCTAssertEqual(app.staticTexts["composer.test.bytes"].label, "")
        app.buttons["composer.test.add"].tap()
        let remove = app.buttons["vvterm.attachment.remove.one.png"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertTrue(app.images["vvterm.attachment.preview.one.png"].waitForExistence(timeout: 5))
        let plus = app.buttons["vvterm.composer.attach"]
        XCTAssertLessThan(plus.frame.maxX, app.images["vvterm.attachment.preview.one.png"].frame.minX)
        XCTAssertEqual(app.staticTexts["composer.test.bytes"].label, "")
        let previews = XCTAttachment(screenshot: app.screenshot())
        previews.name = "Attachments stay in draft"
        previews.lifetime = .keepAlways
        add(previews)
        remove.tap()
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Native composer with attachment"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["vvterm.composer.send"].tap()
        let sent = app.staticTexts["composer.test.sent"]
        expectation(for: NSPredicate(format: "label == %@", "review\nthese /tmp/two.pdf"), evaluatedWith: sent)
        waitForExpectations(timeout: 8)
        let bytes = app.staticTexts["composer.test.bytes"]
        expectation(for: NSPredicate(format: "label CONTAINS %@", "/tmp/two.pdf<CR>"), evaluatedWith: bytes)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(bytes.label.components(separatedBy: "/tmp/two.pdf").count, 2)
        XCTAssertFalse(app.buttons["vvterm.attachment.remove.two.pdf"].exists)
        XCTAssertEqual(editor.value as? String, "")
        app.buttons["vvterm.composer.toggle"].tap()
        XCTAssertFalse(editor.exists)
        XCTAssertTrue(app.buttons["vvterm.keyboard.accessory.attachments"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testFailedUploadKeepsDraftForRetry() {
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        app.textViews["vvterm.composer.text"].tap()
        app.textViews["vvterm.composer.text"].typeText("keep")
        app.buttons["composer.test.fail"].tap()
        XCTAssertEqual(app.buttons["composer.test.fail"].label, "Uploads fail")
        app.buttons["composer.test.add"].tap()
        XCTAssertTrue(app.buttons["vvterm.attachment.remove.two.pdf"].waitForExistence(timeout: 5))
        app.buttons["vvterm.composer.send"].tap()
        let errorAppeared = app.staticTexts["vvterm.composer.error"].waitForExistence(timeout: 5)
        if !errorAppeared {
            add(XCTAttachment(screenshot: app.screenshot()))
            print(app.debugDescription)
        }
        XCTAssertTrue(errorAppeared)
        XCTAssertEqual(app.staticTexts["composer.test.sent"].label, "No input sent")
        XCTAssertEqual(app.textViews["vvterm.composer.text"].value as? String, "keep")
        app.buttons["composer.test.fail"].tap()
        app.buttons["vvterm.composer.send"].tap()
        expectation(for: NSPredicate(format: "label == %@", "keep /tmp/one.png /tmp/two.pdf"), evaluatedWith: app.staticTexts["composer.test.sent"])
        waitForExpectations(timeout: 8)
    }

    @MainActor
    func testDirectAttachmentsOrderVisibilityAndMenuDismissal() {
        let app = launch()
        let attachment = app.buttons["vvterm.keyboard.accessory.attachments"]
        XCTAssertTrue(attachment.waitForExistence(timeout: 8))
        let voice = app.buttons["vvterm.keyboard.accessory.voice"]
        XCTAssertLessThan(voice.frame.midX, attachment.frame.midX)
        attachment.tap()
        XCTAssertTrue(app.buttons["vvterm.attachments.files"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Cancel"].exists)
        app.buttons["vvterm.attachments.files"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(attachment.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["vvterm.composer.error"].exists)
        attachment.tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.35)).tap()
        XCTAssertEqual(app.staticTexts["composer.test.sent"].label, "No input sent")
        let visibility = app.switches["composer.test.visibility"]
        visibility.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(visibility.value as? String, "0")
        XCTAssertFalse(attachment.exists)
        app.buttons["composer.test.add"].tap()
        XCTAssertFalse(app.textViews["vvterm.composer.text"].exists)
        expectation(for: NSPredicate(format: "label == %@", "/tmp/one.png /tmp/two.pdf"), evaluatedWith: app.staticTexts["composer.test.sent"])
        waitForExpectations(timeout: 8)
        XCTAssertEqual(app.staticTexts["composer.test.bytes"].label, "/tmp/one.png /tmp/two.pdf")
        app.buttons["vvterm.composer.toggle"].tap()
        XCTAssertTrue(app.buttons["vvterm.composer.attach"].exists)
    }

    @MainActor
    func testSavedInputModeSettingControlsComposer() {
        let app = launch()
        app.buttons["composer.test.settings"].tap()
        app.buttons["Input Mode"].tap()
        app.segmentedControls["vvterm.input-mode"].buttons["Chat Mode"].tap()
        XCTAssertEqual(app.otherElements["vvterm.settings.inputMode.preview"].value as? String, "Chat Mode")
        XCTAssertTrue(app.staticTexts["Review text and attachments before sending. Choose what the Send button does."].exists)
        let chatPreview = XCTAttachment(screenshot: app.screenshot())
        chatPreview.name = "Chat Mode settings preview"
        chatPreview.lifetime = .keepAlways
        add(chatPreview)
        app.buttons["BackButton"].tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.textViews["vvterm.composer.text"].waitForExistence(timeout: 5))
        app.buttons["composer.test.settings"].tap()
        app.buttons["Input Mode"].tap()
        app.segmentedControls["vvterm.input-mode"].buttons["Normal Mode"].tap()
        XCTAssertEqual(app.otherElements["vvterm.settings.inputMode.preview"].value as? String, "Normal Mode")
        XCTAssertTrue(app.staticTexts["Type directly in the terminal. Attachments are sent immediately."].exists)
        let normalPreview = XCTAttachment(screenshot: app.screenshot())
        normalPreview.name = "Normal Mode settings preview"
        normalPreview.lifetime = .keepAlways
        add(normalPreview)
        app.buttons["BackButton"].tap()
        app.buttons["Done"].tap()
        XCTAssertFalse(app.textViews["vvterm.composer.text"].exists)
        XCTAssertTrue(app.buttons["vvterm.keyboard.accessory.attachments"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testVoiceButtonRecordsIntoEditableDraftWithoutSending() {
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        let record = app.buttons["vvterm.composer.record"]
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["vvterm.composer.send"].exists)
        let emptyScreenshot = XCTAttachment(screenshot: app.screenshot())
        emptyScreenshot.name = "Centered placeholder and record control"
        emptyScreenshot.lifetime = .keepAlways
        add(emptyScreenshot)
        record.tap()
        XCTAssertFalse(app.buttons["vvterm.composer.stop-recording"].exists)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertEqual(app.textViews["vvterm.composer.text"].value as? String, "")
        let promptScreenshot = XCTAttachment(screenshot: app.screenshot())
        promptScreenshot.name = "Hold to record prompt"
        promptScreenshot.lifetime = .keepAlways
        add(promptScreenshot)
        // A tap exits the hold prompt and restores normal editing.
        app.textViews["vvterm.composer.text"].tap()
        app.textViews["vvterm.composer.text"].typeText("typed")
        XCTAssertEqual(app.textViews["vvterm.composer.text"].value as? String, "typed")
        XCTAssertFalse(record.exists)
        app.textViews["vvterm.composer.text"].typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5))
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        let keyboardTop = app.keyboards.firstMatch.frame.minY
        record.press(forDuration: 1.5)
        XCTAssertEqual(app.staticTexts["composer.test.recording-focus"].label, "Recording kept editor")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertEqual(app.keyboards.firstMatch.frame.minY, keyboardTop, accuracy: 1)
        let stop = app.buttons["vvterm.composer.stop-recording"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "Lifting the finger must keep recording active")
        XCTAssertEqual(app.textViews["vvterm.composer.text"].value as? String, "")
        stop.tap()
        XCTAssertEqual(app.textViews["vvterm.composer.text"].value as? String, "Voice draft")
        XCTAssertEqual(app.staticTexts["composer.test.bytes"].label, "")
        XCTAssertTrue(app.buttons["vvterm.composer.send"].exists)
    }
}
#endif
