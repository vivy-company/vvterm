#if os(iOS)
import XCTest
import UIKit

final class TerminalComposerUITests: XCTestCase {
    @MainActor
    func testChatAccessorySendsToTerminalAndPreservesDraft() {
        let app = launch(arguments: ["--composer-accessory", "--vvterm-debug-log=keyboard"])
        app.buttons["vvterm.composer.toggle"].tap()
        let editor = app.textViews["vvterm.composer.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeText("keep draft")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Chat accessory bar"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let tab = app.buttons["vvterm.composer.accessory.system.tab"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        tab.tap()
        expectation(for: NSPredicate(format: "label == %@", "<TAB>"), evaluatedWith: app.staticTexts["composer.test.bytes"])
        waitForExpectations(timeout: 5)
        XCTAssertEqual(editor.value as? String, "keep draft")
        XCTAssertLessThanOrEqual(tab.frame.maxY, editor.frame.minY)
        for id in ["modifier.ctrl", "modifier.alt", "modifier.shift", "system.commandModifier"] {
            XCTAssertFalse(app.buttons["vvterm.composer.accessory.\(id)"].exists)
        }
        for id in ["voice", "attachments", "hide"] {
            XCTAssertFalse(app.buttons["vvterm.keyboard.accessory.\(id)"].exists)
        }
        app.otherElements["composer.test.terminal"]
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.keyboards.firstMatch)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(tab.isHittable)
        XCTAssertLessThanOrEqual(tab.frame.maxY, editor.frame.minY)
        tab.tap()
        expectation(for: NSPredicate(format: "label == %@", "<TAB><TAB>"), evaluatedWith: app.staticTexts["composer.test.bytes"])
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        editor.tap()
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "keep draft")
        app.scrollViews["vvterm.composer.accessory.keys"].swipeLeft()
        let scrolledShot = XCTAttachment(screenshot: app.screenshot())
        scrolledShot.name = "Chat accessory scrolled edges"
        scrolledShot.lifetime = .keepAlways
        add(scrolledShot)
        app.buttons["vvterm.composer.toggle"].tap()
        // Normal mode preserves an explicit keyboard dismissal. Open it through its command.
        if !app.buttons["vvterm.keyboard.accessory.system.tab"].exists {
            app.buttons["composer.test.menu"].tap()
            app.buttons["Keyboard"].tap()
        }
        XCTAssertTrue(app.buttons["vvterm.keyboard.accessory.system.tab"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["vvterm.keyboard.accessory.hide"].exists)
        XCTAssertTrue(app.buttons["vvterm.keyboard.accessory.attachments"].exists)
        XCTAssertFalse(tab.exists)
        let normalShot = XCTAttachment(screenshot: app.screenshot())
        normalShot.name = "Normal capsule accessory"
        normalShot.lifetime = .keepAlways
        add(normalShot)
    }

    @MainActor
    func testChatAccessoryFadesAtPaneEdges() {
        let app = launch(arguments: ["--composer-accessory"])
        app.buttons["vvterm.composer.toggle"].tap()
        let row = app.scrollViews["vvterm.composer.accessory.keys"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let terminal = app.otherElements["composer.test.terminal"]
        XCTAssertEqual(row.frame.minX, terminal.frame.minX, accuracy: 1)
        XCTAssertEqual(row.frame.maxX, terminal.frame.maxX, accuracy: 1)
        row.swipeLeft()
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Pane edge accessory fade"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testInputModePreviewRespondsToKeysAndSend() {
        let app = launch()
        app.buttons["composer.test.settings"].tap()
        app.buttons["Input Mode"].tap()
        let output = app.staticTexts["vvterm.settings.inputMode.preview.output"]
        let ctrl = app.buttons["vvterm.keyboard.accessory.modifier.ctrl"]
        XCTAssertTrue(ctrl.waitForExistence(timeout: 5))
        ctrl.tap()
        let row = app.scrollViews["vvterm.keyboard.accessory.keys"]
        row.swipeLeft()
        let tab = app.buttons["vvterm.keyboard.accessory.system.tab"]
        // Move back if the full swipe passed Tab on a narrow device.
        if !tab.isHittable { row.swipeRight() }
        if !tab.isHittable { row.swipeLeft(velocity: .slow) }
        tab.tap()
        XCTAssertEqual(output.label, "Ctrl+Tab")
        XCTAssertFalse(ctrl.isSelected)
        let normalShot = XCTAttachment(screenshot: app.screenshot())
        normalShot.name = "Normal interactive preview"
        normalShot.lifetime = .keepAlways
        add(normalShot)
        app.segmentedControls["vvterm.input-mode"].buttons["Chat Mode"].tap()
        let accessory = app.switches["vvterm.chat.accessory"]
        accessory.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        app.buttons["vvterm.composer.accessory.system.tab"].tap()
        XCTAssertEqual(output.label, "Tab")
        app.buttons["vvterm.settings.inputMode.preview.send"].tap()
        XCTAssertEqual(output.label, "server:~ $ ls -la")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        let draft = app.textFields["vvterm.settings.inputMode.preview.draft"]
        draft.tap()
        draft.typeText("sample")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["vvterm.settings.inputMode.preview.done"].exists)
        draft.tap()
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        output.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(draft.value as? String, "sample")
        draft.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.buttons["vvterm.settings.inputMode.preview.send"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(output.label, "server:~ $ sample")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Interactive input preview"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testAttachmentMenuPastesTextIntoChatAndNormalInput() {
        for chat in [true, false] {
            let app = launch(arguments: ["--composer-clipboard-text", "--composer-keyboard-diagnostics",
                                         "-terminalInputMode", chat ? "chat" : "direct"])
            defer { app.terminate() }
            let diagnostics = app.staticTexts["composer.test.keyboard"]
            let editor = app.descendants(matching: .any).matching(identifier: "vvterm.composer.text").firstMatch
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
            if chat {
                XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
                for character in "draft " {
                    app.keys[character == " " ? "space" : String(character)].tap()
                }
            }
            let rebuilds = diagnosticToken("inputRebuilds", in: diagnostics)
            XCTAssertNotNil(rebuilds)
            let attach = app.buttons[chat ? "vvterm.composer.attach" : "vvterm.keyboard.accessory.attachments"]
            XCTAssertTrue(attach.waitForExistence(timeout: 5))
            attach.tap()
            app.buttons["vvterm.attachments.paste"].tap()
            if chat {
                expectation(for: NSPredicate(format: "value == %@", "draft clipboard text"), evaluatedWith: editor)
                waitForExpectations(timeout: 5)
                XCTAssertEqual(app.staticTexts["composer.test.bytes"].label, "")
            } else {
                expectation(for: NSPredicate(format: "label == %@", "clipboard text"), evaluatedWith: app.staticTexts["composer.test.bytes"])
                waitForExpectations(timeout: 5)
            }
            XCTAssertFalse(app.staticTexts["vvterm.composer.error"].exists)
            XCTAssertTrue(app.keyboards.firstMatch.exists)
            XCTAssertEqual(diagnosticToken("inputRebuilds", in: diagnostics), rebuilds)
        }
    }

    @MainActor
    func testPhotosPickerOpensDuringOutputAndReturnsTerminalInput() {
        let app = launch(arguments: ["--composer-stream-output", "--composer-keyboard-diagnostics"])
        let diagnostics = app.staticTexts["composer.test.keyboard"]
        XCTAssertTrue(app.buttons["vvterm.keyboard.accessory.attachments"].waitForExistence(timeout: 8))
        app.buttons["vvterm.keyboard.accessory.attachments"].tap()
        app.buttons["vvterm.attachments.photos"].tap()
        let photos = app.navigationBars["Photos"]
        XCTAssertTrue(photos.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.scrollViews["photosView_content_scroll_view"].exists, app.debugDescription)
        expectation(for: NSPredicate(format: "label CONTAINS %@", "renderingPaused=true"), evaluatedWith: diagnostics)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.staticTexts["Loading…"].exists)
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.exists, app.debugDescription)
        cancel.tap()
        expectation(for: NSPredicate(format: "label CONTAINS %@", "renderingPaused=false"), evaluatedWith: diagnostics)
        waitForExpectations(timeout: 8)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        app.keys["a"].tap()
        expectation(for: NSPredicate(format: "label == %@", "a"), evaluatedWith: app.staticTexts["composer.test.bytes"])
        waitForExpectations(timeout: 5)
    }

    @MainActor
    private func diagnosticToken(_ key: String, in element: XCUIElement) -> String? {
        element.label.split(separator: " ").first(where: { $0.hasPrefix("\(key)=") })
            .map { String($0.dropFirst(key.count + 1)) }
    }

    @MainActor
    func testPhotoSelectionKeepsChatDraftAndRestoresKeyboard() throws {
        let app = launch(arguments: ["--composer-keyboard-diagnostics", "-terminalInputMode", "chat"])
        defer { app.terminate() }
        let editor = app.descendants(matching: .any).matching(identifier: "vvterm.composer.text").firstMatch
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        app.keys["a"].tap()
        XCTAssertEqual(editor.value as? String, "a")
        app.buttons["vvterm.composer.attach"].tap()
        app.buttons["vvterm.attachments.photos"].tap()
        let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 15), app.debugDescription)
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        app.buttons["Add"].tap()
        let attachment = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'vvterm.attachment.remove.'")).firstMatch
        XCTAssertTrue(attachment.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(editor.value as? String, "a")
        XCTAssertEqual(app.staticTexts["composer.test.sent"].label, "No input sent")
        app.keys["b"].tap()
        XCTAssertEqual(editor.value as? String, "ab")
    }

    @MainActor
    func testFastPhotoUploadInNormalModeInsertsAfterNativeDismissal() {
        let app = launch(arguments: ["--composer-fast-native-attachment", "-terminalInputMode", "direct"])
        defer { app.terminate() }
        app.buttons["composer.test.photos"].tap()
        let photos = app.navigationBars["Photos"]
        XCTAssertTrue(photos.waitForExistence(timeout: 15), app.debugDescription)
        let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 15), "Requires a simulator photo fixture. \(app.debugDescription)")
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        app.buttons["Add"].tap()
        XCTAssertTrue(photos.waitForNonExistence(timeout: 8))
        let sent = app.staticTexts["composer.test.sent"]
        expectation(for: NSPredicate(format: "label BEGINSWITH '/tmp/'"), evaluatedWith: sent)
        waitForExpectations(timeout: 8)
        let expectedPath = sent.label
        let bytes = app.staticTexts["composer.test.bytes"]
        expectation(for: NSPredicate(format: "label == %@", expectedPath), evaluatedWith: bytes)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.staticTexts["vvterm.composer.error"].exists)
        XCTAssertFalse(expectedPath.contains("<CR>"))
    }

    @MainActor
    func testDisabledVoiceInputHidesMicrophoneAndRestoresTyping() {
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        let record = app.buttons["vvterm.composer.record"]
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.tap()
        app.buttons["composer.test.voice-availability"].tap()
        XCTAssertFalse(record.exists)
        let editor = app.textViews["vvterm.composer.text"]
        editor.tap()
        editor.typeText("text")
        XCTAssertEqual(editor.value as? String, "text")
        editor.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
        XCTAssertFalse(record.exists)
        app.buttons["composer.test.voice-availability"].tap()
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.press(forDuration: 1)
        XCTAssertTrue(app.buttons["vvterm.composer.stop-recording"].exists)
        app.buttons["composer.test.voice-availability"].tap()
        XCTAssertFalse(app.buttons["vvterm.composer.stop-recording"].exists)
        XCTAssertFalse(record.exists)
    }

    @MainActor
    func testChatKeyboardOptionsPersistAndCommandsStayLiteral() {
        let app = launch()
        app.buttons["composer.test.settings"].tap()
        app.buttons["Input Mode"].tap()
        XCTAssertTrue(app.switches["vvterm.composer.keyboard-option.1"].exists)
        let correction = app.switches["vvterm.composer.keyboard-option.1"]
        XCTAssertEqual(correction.value as? String, "0")
        correction.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(correction.value as? String, "1")
        app.segmentedControls["vvterm.input-mode"].buttons["Chat Mode"].tap()
        XCTAssertEqual(correction.value as? String, "1")
        app.navigationBars["Input Mode"].buttons["BackButton"].tap()
        app.buttons["Input Mode"].tap()
        XCTAssertEqual(correction.value as? String, "1")
        correction.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        app.navigationBars["Input Mode"].buttons["BackButton"].tap()
        app.buttons["Done"].tap()
        let editor = app.textViews["vvterm.composer.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let command = "git chekc --name='a--b' "
        editor.typeText(command)
        XCTAssertEqual(editor.value as? String, command)
    }

    @MainActor
    func testTextStepsAppendToDraftAndSendInOrder() {
        let app = launch(arguments: ["--composer-text-fixture"])
        app.buttons["vvterm.composer.toggle"].tap()
        let editor = app.textViews["vvterm.composer.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeText("draft")
        app.buttons["vvterm.composer.send"].tap()
        expectation(for: NSPredicate(format: "label == %@", "Review: draft briefly<CR>"), evaluatedWith: app.staticTexts["composer.test.bytes"])
        waitForExpectations(timeout: 5)
        XCTAssertEqual(editor.value as? String, "")
        editor.typeText("next")
        XCTAssertEqual(editor.value as? String, "next")
    }
}
#endif
