#if os(iOS)
import XCTest

final class NoticePresentationUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testConnectionFailureUsesBottomSheetWithLargePrimaryAction() throws {
        let app = launchNoticeHarness()
        let title = app.staticTexts["Connection Failed"]
        let retry = app.buttons["Retry"]
        let close = app.buttons["vvterm.connectionStatus.close"]

        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(title.frame.minY, app.frame.midY)
        XCTAssertLessThanOrEqual(retry.frame.maxY, app.frame.maxY)
        XCTAssertGreaterThan(retry.frame.width, app.frame.width * 0.75)
    }

    @MainActor
    func testConnectionFailureCloseExposesNavigationWithoutRetrying() throws {
        let app = launchNoticeHarness()
        let title = app.staticTexts["Connection Failed"]
        let close = app.buttons["vvterm.connectionStatus.close"]

        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()

        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Retry"].waitForExistence(timeout: 5))

        let back = app.buttons["vvterm.noticeTest.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["vvterm.noticeTest.serverList"]
                .waitForExistence(timeout: 5)
        )
    }

    @MainActor
    func testDismissedFailureDoesNotImmediatelyReopen() throws {
        let app = launchNoticeHarness()
        let title = app.staticTexts["Connection Failed"]
        let close = app.buttons["vvterm.connectionStatus.close"]

        XCTAssertTrue(title.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))

        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(close.exists)
        XCTAssertTrue(app.buttons["Retry"].exists)
    }

    @MainActor
    func testRetryFromDismissedBannerCanPresentANewFailure() throws {
        let app = launchNoticeHarness()
        let title = app.staticTexts["Connection Failed"]
        let close = app.buttons["vvterm.connectionStatus.close"]

        XCTAssertTrue(title.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))

        let retry = app.buttons["Retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        retry.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 10))
    }

    @MainActor
    func testDisconnectedSheetSupportsSwipeDismissalAndKeepsReconnect() throws {
        let app = launchNoticeHarness(
            additionalArguments: ["--vvterm-ui-test-notice-disconnected"]
        )
        let title = app.staticTexts["Disconnected"]
        let close = app.buttons["vvterm.connectionStatus.close"]

        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Reconnect"].waitForExistence(timeout: 5))
        close.swipeDown()

        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Reconnect"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["vvterm.noticeTest.back"].exists)
    }

    @MainActor
    func testHostKeyFailureRetainsCloseAndTrustActions() throws {
        let app = launchNoticeHarness(
            additionalArguments: ["--vvterm-ui-test-notice-host-key"]
        )

        XCTAssertTrue(app.staticTexts["Connection Failed"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["vvterm.connectionStatus.close"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Trust New Host Key"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testInitialConnectionUsesNonBlockingTopBanner() throws {
        let app = launchNoticeHarness(additionalArguments: ["--vvterm-ui-test-notice-connecting"])
        let title = app.staticTexts["Connecting to production..."]
        let close = app.buttons["vvterm.connectionStatus.close"]
        let terminal = app.staticTexts["$ ssh production"]
        let banner = app.descendants(matching: .any)
            .matching(identifier: "vvterm.notice.banner")
            .firstMatch

        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        XCTAssertFalse(close.waitForExistence(timeout: 1))
        XCTAssertLessThan(banner.frame.maxY, app.frame.midY)
        XCTAssertEqual(banner.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertGreaterThanOrEqual(banner.frame.minX, app.frame.minX + 12)
        XCTAssertLessThanOrEqual(banner.frame.maxX, app.frame.maxX - 12)
        XCTAssertLessThan(banner.frame.width, app.frame.width * 0.8)
    }

    @MainActor
    func testConnectionBannerCentersInContentBesideControlRail() throws {
        let app = launchNoticeHarness(additionalArguments: [
            "--vvterm-ui-test-notice-connecting", "--vvterm-ui-test-notice-control-rail"
        ])
        let banner = app.descendants(matching: .any)
            .matching(identifier: "vvterm.notice.banner").firstMatch
        let rail = app.descendants(matching: .any)
            .matching(identifier: "vvterm.noticeTest.controlRail").firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        XCTAssertTrue(rail.waitForExistence(timeout: 5))
        XCTAssertEqual(banner.frame.midX, (app.frame.minX + rail.frame.minX) / 2, accuracy: 2)
        XCTAssertLessThanOrEqual(banner.frame.maxX, rail.frame.minX - 12)
    }

    @MainActor
    func testBrowseRexSessionsGroupsExternalAndEmptySessions() {
        let app = launchNoticeHarness(
            additionalArguments: ["--vvterm-ui-test-connection-banner-handoff", "--vvterm-ui-test-rex-picker"]
        )
        let title = app.navigationBars["Choose Rex session"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Build host"].exists)
        XCTAssertTrue(app.staticTexts["Empty session"].exists)
        XCTAssertTrue(app.buttons["New terminal in this session"].exists)
        let terminal = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Tests · Worker 1")).firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        XCTAssertTrue(terminal.label.contains("swift"))
        XCTAssertTrue(terminal.label.contains("Compile sample 1"))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Tests · Worker 2")).firstMatch.exists)
        terminal.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testRexSessionsScrollAboveActions() {
        let app = launchNoticeHarness(
            additionalArguments: ["--vvterm-ui-test-connection-banner-handoff", "--vvterm-ui-test-rex-picker"]
        )
        let list = app.collectionViews.firstMatch
        let create = app.buttons["tmuxNewSessionButton"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        XCTAssertEqual(create.label, "New Tab")
        XCTAssertFalse(app.buttons["New session"].exists)
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        list.swipeUp()
        XCTAssertLessThanOrEqual(list.frame.maxY, create.frame.minY)
        let last = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Tests · Worker 18")).firstMatch
        for _ in 0..<5 {
            if last.isHittable && last.frame.maxY <= list.frame.maxY { break }
            list.swipeUp()
        }
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "Rex session list after scrolling"
        preview.lifetime = .keepAlways
        add(preview)
        XCTAssertTrue(last.isHittable)
        XCTAssertLessThanOrEqual(last.frame.maxY, list.frame.maxY)
        last.tap()
        XCTAssertTrue(create.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testRemoteSessionSheetCanCloseWithNativeDismissButton() throws {
        let app = launchNoticeHarness(additionalArguments: ["--vvterm-ui-test-connection-banner-handoff"])
        let title = app.navigationBars["Choose tmux session"]
        let close = app.buttons["tmuxCloseButton"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testInitialConnectionBannerYieldsToTmuxSelectionSheet() throws {
        let app = launchNoticeHarness(
            additionalArguments: ["--vvterm-ui-test-connection-banner-handoff"]
        )
        let connecting = app.staticTexts["Connecting to production..."]
        let tmuxTitle = app.navigationBars["Choose tmux session"]

        XCTAssertTrue(connecting.waitForExistence(timeout: 10))
        XCTAssertTrue(tmuxTitle.waitForExistence(timeout: 10))
        XCTAssertFalse(connecting.exists)
    }

    @MainActor
    func testInactiveSplitPaneCannotPresentConnectionBanner() throws {
        let app = launchNoticeHarness(
            additionalArguments: ["--vvterm-ui-test-inactive-connection-banner"]
        )
        let terminal = app.staticTexts["$ ssh production"]
        let inactiveConnecting = app.staticTexts["Connecting to inactive split..."]

        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        XCTAssertFalse(inactiveConnecting.waitForExistence(timeout: 2))
    }

    @MainActor
    func testFilesOperationNoticeRemainsVisibleOnPushedPreview() throws {
        let app = launchNoticeHarness(additionalArguments: ["--vvterm-ui-test-notice-files-preview"])
        let previewNavigationBar = app.navigationBars["report.pdf"]
        let operationTitle = app.staticTexts["Downloading"]

        XCTAssertTrue(previewNavigationBar.waitForExistence(timeout: 10))
        XCTAssertTrue(operationTitle.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(operationTitle.frame.minY, app.frame.midY)
    }

    @MainActor
    func testFilesEntryCanReopenPreviewAfterBackNavigation() throws {
        let app = launchNoticeHarness(additionalArguments: ["--vvterm-ui-test-notice-files-preview"])
        let previewNavigationBar = app.navigationBars["report.pdf"]

        XCTAssertTrue(previewNavigationBar.waitForExistence(timeout: 10))
        previewNavigationBar.buttons.firstMatch.tap()

        XCTAssertTrue(app.navigationBars["Files"].waitForExistence(timeout: 5))
        let entry = app.buttons["vvterm.noticeTest.filesEntry"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        XCTAssertTrue(previewNavigationBar.waitForExistence(timeout: 5))
    }

    @MainActor
    func testConcurrentOperationsStackAboveBottomToolbar() throws {
        let app = launchNoticeHarness(additionalArguments: ["--vvterm-ui-test-notice-operation-stack"])
        let first = app.staticTexts["Upload 1"]
        let second = app.staticTexts["Upload 2"]
        let third = app.staticTexts["Upload 3"]
        let stackCount = app.otherElements["vvterm.notice.operationStackCount"]
        let toolbarButton = app.buttons["vvterm.noticeTest.bottomToolbar"]

        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertTrue(third.waitForExistence(timeout: 5))
        XCTAssertTrue(stackCount.waitForExistence(timeout: 5))
        XCTAssertTrue(toolbarButton.waitForExistence(timeout: 5))
        XCTAssertEqual(stackCount.label, "3")
        XCTAssertLessThan(first.frame.maxY, second.frame.minY)
        XCTAssertLessThan(second.frame.maxY, third.frame.minY)
        XCTAssertLessThan(third.frame.maxY, toolbarButton.frame.minY)
    }

    @MainActor
    func testDiagnosticBannerExpandsCopiesScrollsAndDismisses() throws {
        let app = launchNoticeHarness(
            additionalArguments: ["--vvterm-ui-test-notice-diagnostics"]
        )
        let details = app.descendants(matching: .any)
            .matching(identifier: "vvterm.notice.details")
            .firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 10))
        details.tap()

        let detailText = app.descendants(matching: .any)
            .matching(identifier: "vvterm.notice.detailText")
            .firstMatch
        let copy = app.descendants(matching: .any)
            .matching(identifier: "vvterm.notice.copyDiagnostics")
            .firstMatch
        XCTAssertTrue(detailText.waitForExistence(timeout: 5))
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        detailText.swipeUp()
        copy.tap()
        XCTAssertEqual(copy.label, "Copied")

        let close = app.descendants(matching: .any)
            .matching(identifier: "vvterm.notice.detailClose")
            .firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()

        let dismiss = app.descendants(matching: .any)
            .matching(identifier: "vvterm.notice.dismiss")
            .firstMatch
        let banner = app.descendants(matching: .any)
            .matching(identifier: "vvterm.notice.banner")
            .firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        XCTAssertTrue(dismiss.exists)
        dismiss.tap()
        XCTAssertTrue(banner.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func launchNoticeHarness(additionalArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "--vvterm-ui-test-notice-harness",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US"
        ] + additionalArguments
        app.launch()
        return app
    }
}
#endif
