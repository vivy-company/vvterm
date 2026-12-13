#if os(iOS)
import XCTest
import UIKit

extension TerminalComposerUITests {
    @MainActor
    func testSendSettingsAreChatOnlyAndTextStepsUseCommandEditor() {
        let app = launch()
        app.buttons["composer.test.settings"].tap()
        app.buttons["Input Mode"].tap()
        XCTAssertFalse(app.buttons["Customize Send Action"].exists)
        XCTAssertFalse(app.switches["vvterm.chat.accessory"].exists)
        app.segmentedControls["vvterm.input-mode"].buttons["Chat Mode"].tap()
        let accessory = app.switches["vvterm.chat.accessory"]
        XCTAssertEqual(accessory.value as? String, "0")
        accessory.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(accessory.value as? String, "1")
        let previewShot = XCTAttachment(screenshot: app.screenshot())
        previewShot.name = "Chat accessory settings preview"
        previewShot.lifetime = .keepAlways
        add(previewShot)
        app.buttons["Customize Send Action"].tap()
        app.buttons["vvterm.composer.add-action"].tap()
        app.textFields["vvterm.composer.action-name"].tap()
        app.textFields["vvterm.composer.action-name"].typeText("Saved prompt")
        app.buttons["vvterm.composer.add-step"].tap()
        XCTAssertFalse(app.buttons["Prompt"].exists)
        app.buttons["Text"].tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'vvterm.composer.step.' AND label BEGINSWITH 'Text'")).firstMatch.tap()
        let text = app.textViews["vvterm.composer.step-text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText("Review this code.\n")
        XCTAssertEqual(text.value as? String, "Review this code.\n")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Saved text step editor"
        shot.lifetime = .keepAlways
        add(shot)
        app.navigationBars["Text"].buttons["BackButton"].tap()
        app.buttons["vvterm.composer.save-action"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Saved prompt'")).firstMatch.waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Saved prompt'")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'vvterm.composer.step.' AND label BEGINSWITH 'Text'")).firstMatch.tap()
        XCTAssertEqual(text.value as? String, "Review this code.\n")
        app.navigationBars["Text"].buttons["BackButton"].tap()
        app.buttons["vvterm.composer.save-action"].tap()
        app.navigationBars["Customize Send Action"].buttons["BackButton"].tap()
        app.segmentedControls["vvterm.input-mode"].buttons["Normal Mode"].tap()
        XCTAssertFalse(app.buttons["Customize Send Action"].exists)
    }

    @MainActor
    func testEmptySendAndHoldMenuKeepChatFocus() {
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        let send = app.buttons["vvterm.composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertTrue(send.isEnabled)
        let record = app.buttons["vvterm.composer.record"]
        XCTAssertGreaterThan(record.frame.minX, send.frame.maxX)
        XCTAssertEqual(record.frame.width, 40, accuracy: 1)
        XCTAssertEqual(record.frame.midY, app.buttons["vvterm.composer.attach"].frame.midY, accuracy: 1)
        let layout = XCTAttachment(screenshot: app.screenshot())
        layout.name = "Separate microphone button"
        layout.lifetime = .keepAlways
        add(layout)
        send.tap()
        let bytes = app.staticTexts["composer.test.bytes"]
        expectation(for: NSPredicate(format: "label == %@", "<CR>"), evaluatedWith: bytes)
        waitForExpectations(timeout: 5)
        send.press(forDuration: 0.7)
        app.buttons["vvterm.composer.action.704D03A6-3602-462F-8DF1-1A7D2A0EE003"].tap()
        expectation(for: NSPredicate(format: "label == %@", "<CR><TAB>"), evaluatedWith: bytes)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        let editor = app.textViews["vvterm.composer.text"]
        editor.typeText("insert")
        XCTAssertFalse(record.exists)
        send.press(forDuration: 0.7)
        app.buttons["vvterm.composer.action.704D03A6-3602-462F-8DF1-1A7D2A0EE002"].tap()
        expectation(for: NSPredicate(format: "label == %@", "<CR><TAB>insert"), evaluatedWith: bytes)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(editor.value as? String, "")
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        editor.typeText("queue")
        send.press(forDuration: 0.7)
        app.buttons["vvterm.composer.action.704D03A6-3602-462F-8DF1-1A7D2A0EE003"].tap()
        expectation(for: NSPredicate(format: "label == %@", "<CR><TAB>insertqueue<TAB>"), evaluatedWith: bytes)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        add(XCTAttachment(screenshot: app.screenshot()))
    }

    @MainActor
    func testCustomSequenceCanBecomePrimaryAndSurvivesRelaunch() {
        var app = launch()
        app.buttons["composer.test.settings"].tap()
        app.buttons["Input Mode"].tap()
        XCTAssertFalse(app.buttons["Customize Send Action"].exists)
        app.segmentedControls["vvterm.input-mode"].buttons["Chat Mode"].tap()
        app.buttons["Customize Send Action"].tap()
        app.buttons["vvterm.composer.add-action"].tap()
        let name = app.textFields["vvterm.composer.action-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Double Enter")
        app.buttons["vvterm.composer.add-step"].tap()
        app.buttons["Shortcut"].tap()
        app.buttons["vvterm.composer.save-action"].tap()
        app.buttons["vvterm.composer.primary-action"].tap()
        app.buttons["Double Enter"].tap()
        add(XCTAttachment(screenshot: app.screenshot()))
        app.terminate()
        app = launch(arguments: ["--preserve-composer-actions"])
        app.buttons["vvterm.composer.toggle"].tap()
        let send = app.buttons["vvterm.composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertEqual(send.value as? String, "Double Enter")
        app.textViews["vvterm.composer.text"].typeText("twice")
        send.tap()
        let bytes = app.staticTexts["composer.test.bytes"]
        expectation(for: NSPredicate(format: "label == %@", "twice<CR><CR>"), evaluatedWith: bytes)
        waitForExpectations(timeout: 5)
        send.tap()
        expectation(for: NSPredicate(format: "label == %@", "twice<CR><CR><CR><CR>"), evaluatedWith: bytes)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
    }

    @MainActor
    func testGalleryVideoUsesChatDraftAndNormalImmediateSending() throws {
        // Seed a short video and a photo with simctl addmedia, then enable this in the test runner.
        guard ProcessInfo.processInfo.environment["VVTERM_UI_TEST_GALLERY"] == "1" else {
            throw XCTSkip("Requires simulator Photos fixtures and VVTERM_UI_TEST_GALLERY=1")
        }
        let app = launch()
        for chat in [true, false] {
            app.buttons["vvterm.composer.toggle"].tap()
            let attachID = chat ? "vvterm.composer.attach" : "vvterm.keyboard.accessory.attachments"
            XCTAssertTrue(app.buttons[attachID].waitForExistence(timeout: 5))
            app.buttons[attachID].tap()
            app.buttons["vvterm.attachments.photos"].tap()
            let video = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Video,'")).firstMatch
            XCTAssertTrue(video.waitForExistence(timeout: 10), app.debugDescription)
            video.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'")).firstMatch
            XCTAssertTrue(photo.exists, app.debugDescription)
            // Photos can report an invalid accessibility activation point for an edge tile.
            photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            app.buttons["Add"].tap()
            let sent = app.staticTexts["composer.test.sent"]
            if chat {
                let removals = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'vvterm.attachment.remove.'"))
                expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: removals)
                waitForExpectations(timeout: 10)
                XCTAssertEqual(sent.label, "No input sent")
                let send = app.buttons["vvterm.composer.send"]
                expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: send)
                waitForExpectations(timeout: 10)
                add(XCTAttachment(screenshot: app.screenshot()))
                send.tap()
            } else {
                XCTAssertFalse(app.textViews["vvterm.composer.text"].exists)
            }
            let bytes = app.staticTexts["composer.test.bytes"]
            expectation(for: NSPredicate(format: "label CONTAINS %@", chat ? "<CR>" : "<CR>/tmp/"), evaluatedWith: bytes)
            waitForExpectations(timeout: 10)
            let names = sent.label.components(separatedBy: " /tmp/")
            XCTAssertEqual(names.count, 2)
            XCTAssertTrue(names[0].lowercased().hasSuffix(".mp4"), sent.label)
            XCTAssertTrue(names[1].lowercased().hasSuffix(".png"), sent.label)
            XCTAssertEqual(bytes.label.filter { $0 == "<" }.count, 1, "Only Chat Send must press Enter")
        }
    }

    @MainActor
    func testChatLinksWorkWithoutTakingTerminalKeyboardOwnership() throws {
        let app = launch(arguments: ["--composer-content-fixture"])
        app.buttons["vvterm.composer.toggle"].tap()
        let terminal = app.otherElements["composer.test.terminal"]
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.8)).tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.keyboards.firstMatch)
        waitForExpectations(timeout: 5)
        let point = try contentPoint(in: app, row: 2.5)
        point.tap()
        let alert = app.alerts["Open Link"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts["https://example.com/chat"].exists)
        alert.buttons["Cancel"].tap()
        XCTAssertEqual(app.staticTexts["composer.test.sent"].label, "No input sent")
        point.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Open"].tap()
        XCTAssertEqual(app.staticTexts["composer.test.sent"].label, "https://example.com/chat")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        app.buttons["Read selection"].tap()
        XCTAssertTrue(app.staticTexts["composer.test.content"].label.contains("terminalInput=false"))
    }

    @MainActor
    func testChatAndNormalWordAndLineSelection() throws {
        let app = launch(arguments: ["--composer-content-fixture"])
        for chat in [false, true] {
            if chat { app.buttons["vvterm.composer.toggle"].tap() }
            let point = try contentPoint(in: app, row: 1.5)
            point.doubleTap()
            app.buttons["Read selection"].tap()
            XCTAssertEqual(selectedText(in: app), "two", app.staticTexts["composer.test.content"].label)
            // Tap away before starting a fresh three-tap gesture.
            app.otherElements["composer.test.terminal"].coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.8)).tap()
            app.buttons["Read selection"].tap()
            app.otherElements["composer.test.terminal"].tap(withNumberOfTaps: 3, numberOfTouches: 1)
            app.buttons["Read selection"].tap()
            XCTAssertEqual(selectedText(in: app), "one two three")
            if chat {
                XCTAssertTrue(app.staticTexts["composer.test.content"].label.contains("terminalInput=false"))
            }
            app.otherElements["composer.test.terminal"].coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.8)).tap()
            try contentPoint(in: app, row: 1.5).press(forDuration: 0.6)
            app.buttons["Read selection"].tap()
            XCTAssertEqual(selectedText(in: app), "two", app.staticTexts["composer.test.content"].label)
        }
    }

    @MainActor
    func testControlCenterPreservesChatDraftAndKeyboard() {
        let app = launch()
        app.buttons["vvterm.composer.toggle"].tap()
        let editor = app.textViews["vvterm.composer.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeText("before")
        let frame = editor.frame
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.01))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.65)))
        XCTAssertTrue(springboard.otherElements["cc-root-folder-view"].waitForExistence(timeout: 5), springboard.debugDescription)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
            .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)))
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.frame.minY, frame.minY, accuracy: 1)
        XCTAssertEqual(editor.value as? String, "before")
        editor.typeText(" after")
        XCTAssertEqual(editor.value as? String, "before after")
        XCTAssertEqual(app.staticTexts["composer.test.bytes"].label, "")
    }
}
#endif
