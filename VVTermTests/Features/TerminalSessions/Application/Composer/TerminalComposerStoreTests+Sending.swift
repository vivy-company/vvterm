import Combine
import XCTest
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif
@testable import VVTerm

extension TerminalComposerStoreTests {
    func testSendUploadsInOrderAndSubmitsOnceThenClearsDraft() async throws {
        let fixture = Fixture()
        let store = fixture.store()
        XCTAssertEqual(store.mode, .direct)
        store.setMode(.chat)
        store.draft = "review\nthese"
        try store.add([payload("one.png"), payload("two.pdf")])
        await finish(store)
        await finish(store) { store.send() }
        XCTAssertEqual(fixture.uploaded, ["one.png", "two.pdf"])
        XCTAssertEqual(fixture.sent, ["review\nthese /tmp/one.png /tmp/two.pdf"])
        XCTAssertEqual(fixture.sentActions, [.send])
        XCTAssertTrue(store.draft.isEmpty)
        XCTAssertTrue(store.attachments.isEmpty)
        XCTAssertTrue(fixture.removed.isEmpty)
    }

    func testPartialFailureKeepsWholeDraftAndCleansUpThenRetrySendsAll() async throws {
        let fixture = Fixture()
        fixture.failingName = "two.pdf"
        let store = fixture.store()
        store.setMode(.chat)
        store.draft = "review"
        try store.add([payload("one.png"), payload("two.pdf")])
        await finish(store)
        XCTAssertTrue(fixture.sent.isEmpty)
        XCTAssertEqual(fixture.removed, ["/tmp/one.png"])
        XCTAssertEqual(store.draft, "review")
        XCTAssertEqual(store.attachments.count, 2)
        guard case .failed(let message) = store.operation else { return XCTFail("Expected failure") }
        XCTAssertTrue(message.contains("two.pdf"))
        fixture.failingName = nil
        await finish(store)
        await finish(store) { store.send() }
        XCTAssertEqual(fixture.sent, ["review /tmp/one.png /tmp/two.pdf"])
    }

    func testChatLoadUploadsBeforeSendButKeepsPathsInDraft() async {
        let fixture = Fixture()
        let store = fixture.store()
        store.setMode(.chat)
        let file = payload("file.txt")
        await finish(store) { store.load { [file] } }
        XCTAssertEqual(fixture.uploaded, ["file.txt"])
        XCTAssertTrue(fixture.sent.isEmpty)
        XCTAssertEqual(store.attachments.map(\.id), [file.id])
        await finish(store)
        await finish(store) { store.send() }
        XCTAssertEqual(fixture.uploaded, ["file.txt"])
        XCTAssertEqual(fixture.sent, ["/tmp/file.txt"])
    }

    func testDirectLoadSendsOnlyAttachmentsAndDoesNotEnter() async {
        let fixture = Fixture()
        let store = fixture.store()
        store.draft = "saved chat draft"
        let file = payload("file.txt")
        await finish(store) { store.load { [file] } }
        XCTAssertEqual(fixture.sent, ["/tmp/file.txt"])
        XCTAssertEqual(fixture.sentActions, [.insert])
        XCTAssertEqual(store.draft, "saved chat draft")
    }

    func testFastNativePickerUploadRetainsAttachmentUntilDismissal() async {
        for source in [TerminalComposerStore.AttachmentSource.camera, .photos, .files] {
            let fixture = Fixture()
            fixture.rejectSubmit = true
            let store = fixture.store()
            let file = payload("file.txt")
            store.attachmentSource = source
            store.attachmentPickerWillPresent()
            store.attachmentSource = nil
            store.load { [file] }
            for _ in 0..<200 where fixture.uploaded.isEmpty { await Task.yield() }
            for _ in 0..<20 { await Task.yield() }

            XCTAssertEqual(fixture.uploaded, ["file.txt"])
            XCTAssertTrue(fixture.sent.isEmpty)
            XCTAssertTrue(fixture.removed.isEmpty)
            XCTAssertEqual(store.attachments.map(\.id), [file.id])
            if case .failed = store.operation { XCTFail("Picker dismissal must not reject a fast upload") }
            store.tearDown()
        }
    }

    func testPickerDismissalWaitsForInputAndInsertsOnceWithoutUploadingAgain() async {
        for source in [TerminalComposerStore.AttachmentSource.camera, .photos, .files] {
            let fixture = Fixture()
            fixture.rejectSubmit = true
            let store = fixture.store()
            let file = payload("file.txt")
            store.attachmentSource = source
            store.attachmentPickerWillPresent()
            store.attachmentSource = nil
            store.load { [file] }
            await waitForInput(store)

            store.attachmentPickerDidDismiss()
            store.reconcileAttachmentSubmission(isPaneActive: true)
            XCTAssertEqual(store.operation, .waitingForInput)
            XCTAssertTrue(fixture.sent.isEmpty)
            XCTAssertTrue(fixture.removed.isEmpty)

            fixture.rejectSubmit = false
            store.reconcileAttachmentSubmission(isPaneActive: true)
            store.reconcileAttachmentSubmission(isPaneActive: true)
            await finish(store)
            XCTAssertEqual(fixture.uploaded, ["file.txt"])
            XCTAssertEqual(fixture.sent, ["/tmp/file.txt"])
            XCTAssertEqual(fixture.sentActions, [.insert])
            XCTAssertTrue(store.attachments.isEmpty)
            XCTAssertTrue(fixture.removed.isEmpty)
        }
    }

    func testLeavingPaneOrChangingModeCancelsWaitingAttachmentInsert() async {
        for changesMode in [false, true] {
            let fixture = Fixture()
            fixture.rejectSubmit = true
            let store = fixture.store()
            let file = payload("file.txt")
            store.attachmentSource = .files
            store.attachmentPickerWillPresent()
            store.attachmentSource = nil
            store.load { [file] }
            await waitForInput(store)

            if changesMode { store.setMode(.chat) }
            else { store.reconcileAttachmentSubmission(isPaneActive: false) }
            store.attachmentPickerDidDismiss()
            fixture.rejectSubmit = false
            store.reconcileAttachmentSubmission(isPaneActive: true)
            for _ in 0..<200 where fixture.removed.isEmpty { await Task.yield() }
            XCTAssertTrue(fixture.sent.isEmpty)
            XCTAssertEqual(fixture.removed, ["/tmp/file.txt"])
            XCTAssertFalse(store.isBusy)
        }
    }

    func testChatPickerUploadKeepsDraftWithoutWaitingForDirectInput() async {
        let fixture = Fixture()
        fixture.rejectSubmit = true
        let store = fixture.store()
        store.setMode(.chat)
        store.draft = "keep draft"
        store.attachmentSource = .photos
        store.attachmentPickerWillPresent()
        store.attachmentSource = nil
        let file = payload("file.txt")
        await finish(store) { store.load { [file] } }
        XCTAssertEqual(fixture.uploaded, ["file.txt"])
        XCTAssertEqual(store.attachments.map(\.id), [file.id])
        XCTAssertEqual(store.draft, "keep draft")
        XCTAssertTrue(fixture.sent.isEmpty)
        store.tearDown()
    }

    func testCancelDuringUploadNeverSubmitsLateResultAndCleansItUp() async throws {
        let began = expectation(description: "upload started")
        let cleaned = expectation(description: "upload cleaned")
        var continuation: CheckedContinuation<RemoteClipboardUpload, Never>?
        var sent = false
        let store = TerminalComposerStore(resolveRoute: {
            TerminalAttachmentRoute(upload: { _ in
                await withCheckedContinuation { continuation = $0; began.fulfill() }
            }, remove: { uploads in
                XCTAssertEqual(uploads.map(\.remotePath), ["/tmp/one"])
                cleaned.fulfill()
            })
        }, submit: { _, _ in sent = true })
        store.setMode(.chat)
        store.draft = "keep"
        try store.add([payload("one")])
        store.send()
        await fulfillment(of: [began], timeout: 2)
        store.cancel()
        continuation?.resume(returning: upload("one"))
        await fulfillment(of: [cleaned], timeout: 2)
        XCTAssertFalse(sent)
        XCTAssertEqual(store.draft, "keep")
        XCTAssertEqual(store.attachments.count, 1)
    }

    func testRouteRejectionDoesNotClearStateAndRemovalReleasesPayloads() async throws {
        let fixture = Fixture()
        fixture.rejectSubmit = true
        let store = fixture.store()
        store.setMode(.chat)
        store.draft = "keep"
        try store.add([payload("file")])
        await finish(store)
        await finish(store) { store.send() }
        XCTAssertEqual(store.attachments.count, 1)
        XCTAssertEqual(fixture.removed, ["/tmp/file"])
        store.tearDown()
        XCTAssertTrue(store.attachments.isEmpty)
        XCTAssertTrue(store.draft.isEmpty)
    }

    func testLimitAndRemovalAreAtomicAndTextOnlySendWorks() async throws {
        let fixture = Fixture()
        let store = fixture.store()
        store.setMode(.chat)
        let files = (0..<20).map { payload("\($0)") }
        try store.add(files)
        XCTAssertThrowsError(try store.add([payload("overflow")]))
        XCTAssertEqual(store.attachments.count, 20)
        store.removeAttachment(files[0].id)
        XCTAssertEqual(store.attachments.first?.suggestedFilename, "1")
        store.discardAttachments()
        store.draft = "hello"
        await finish(store)
        await finish(store) { store.send() }
        XCTAssertEqual(fixture.sent, ["hello"])
        XCTAssertTrue(fixture.uploaded.isEmpty)
    }

    func testRemovingPreparedAttachmentDeletesOnlyItsRemoteCopy() async throws {
        let fixture = Fixture()
        let store = fixture.store()
        store.setMode(.chat)
        let first = payload("one"), second = payload("two")
        try store.add([first, second])
        await finish(store)
        XCTAssertEqual(fixture.uploaded, ["one", "two"])
        store.removeAttachment(first.id)
        await finish(store) { store.send() }
        XCTAssertEqual(fixture.removed, ["/tmp/one"])
        XCTAssertEqual(fixture.uploaded, ["one", "two"])
        XCTAssertEqual(fixture.sent, ["/tmp/two"])
    }

    func testDiscardAndModeChangeDeletePreparedFilesWithoutSubmitting() async throws {
        for changeMode in [false, true] {
            let fixture = Fixture()
            let store = fixture.store()
            store.setMode(.chat)
            try store.add([payload("one")])
            await finish(store)
            if changeMode { store.setMode(.direct) } else { store.discardAttachments() }
            for _ in 0..<10 where fixture.removed.isEmpty { await Task.yield() }
            XCTAssertEqual(fixture.removed, ["/tmp/one"])
            XCTAssertTrue(fixture.sent.isEmpty)
            XCTAssertTrue(store.attachments.isEmpty)
        }
    }

    func testRemovedInFlightAttachmentIsDeletedAndNeverSubmitted() async throws {
        let began = expectation(description: "upload started")
        let cleaned = expectation(description: "removed upload deleted")
        var continuation: CheckedContinuation<RemoteClipboardUpload, Never>?
        var sent = false
        let store = TerminalComposerStore(resolveRoute: {
            TerminalAttachmentRoute(upload: { _ in
                await withCheckedContinuation { continuation = $0; began.fulfill() }
            }, remove: { _ in cleaned.fulfill() })
        }, submit: { _, _ in sent = true })
        store.setMode(.chat)
        let file = payload("one")
        try store.add([file])
        await fulfillment(of: [began], timeout: 2)
        store.removeAttachment(file.id)
        continuation?.resume(returning: upload("one"))
        await fulfillment(of: [cleaned], timeout: 2)
        await finish(store)
        XCTAssertFalse(sent)
        XCTAssertTrue(store.attachments.isEmpty)
    }

    func testReconnectReplacesPreparedRouteBeforeSending() async throws {
        var connection = 1
        var uploads: [Int] = []
        var removed: [Int] = []
        var sent: [Int] = []
        let store = TerminalComposerStore(resolveRoute: {
            let selected = connection
            return TerminalAttachmentRoute(isCurrent: { connection == selected }, upload: { _ in
                uploads.append(selected)
                return RemoteClipboardUpload(remotePath: "/tmp/file", pastedPathToken: "/tmp/file", mimeType: "text/plain", sizeBytes: 1)
            }, remove: { _ in removed.append(selected) })
        }, submit: { _, _ in sent.append(connection) })
        store.setMode(.chat)
        try store.add([payload("one")])
        await finish(store)
        connection = 2
        await finish(store) { store.send() }
        XCTAssertEqual(uploads, [1, 2])
        XCTAssertEqual(removed, [1])
        XCTAssertEqual(sent, [2])
    }

    func testRemoteRemovalFailureIsReported() async throws {
        let store = TerminalComposerStore(resolveRoute: {
            TerminalAttachmentRoute(upload: { _ in
                RemoteClipboardUpload(remotePath: "/tmp/file", pastedPathToken: "/tmp/file", mimeType: "text/plain", sizeBytes: 1)
            }, remove: { _ in throw TerminalAttachmentError.unavailable })
        }, submit: { _, _ in })
        store.setMode(.chat)
        let file = payload("one")
        try store.add([file])
        await finish(store)
        store.removeAttachment(file.id)
        for _ in 0..<100 where store.cleanupError == nil { await Task.yield() }
        XCTAssertNotNil(store.cleanupError)
        store.dismissCleanupError()
        XCTAssertNil(store.cleanupError)
    }

    func testNormalModeFailureCannotResendHiddenFilesWithNextSelection() async {
        let fixture = Fixture()
        fixture.failingName = "failed.txt"
        let store = fixture.store()
        let failed = payload("failed.txt")
        await finish(store) { store.load { [failed] } }
        guard case .failed = store.operation else { return XCTFail("Expected error notice") }
        XCTAssertTrue(store.attachments.isEmpty)
        fixture.failingName = nil
        let next = payload("next.txt")
        await finish(store) { store.load { [next] } }
        XCTAssertEqual(fixture.sent, ["/tmp/next.txt"])
    }

    private func waitForInput(_ store: TerminalComposerStore) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while store.operation != .waitingForInput && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(store.operation, .waitingForInput)
        XCTAssertTrue(store.isBusy)
    }

    func finish(_ store: TerminalComposerStore, action: () -> Void = {}) async {
        action()
        let deadline = ContinuousClock.now + .seconds(3)
        while store.isBusy && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(store.isBusy, "Operation did not finish")
    }

    func payload(_ name: String) -> TerminalAttachmentPayload {
        TerminalAttachmentPayload(data: Data([1]), contentType: .data, suggestedFilename: name)
    }

    func upload(_ name: String) -> RemoteClipboardUpload {
        RemoteClipboardUpload(remotePath: "/tmp/\(name)", pastedPathToken: "/tmp/\(name)", mimeType: "application/octet-stream", sizeBytes: 1)
    }

    @MainActor
    final class Fixture {
        var routeResolutions = 0
        var uploaded: [String] = []
        var removed: [String] = []
        var sent: [String] = []
        var sentActions: [TerminalComposerSendAction] = []
        var failingName: String?
        var rejectSubmit = false
        func store() -> TerminalComposerStore {
            TerminalComposerStore(resolveRoute: { [self] in
                routeResolutions += 1
                return TerminalAttachmentRoute(upload: { [self] attachment in
                    if attachment.suggestedFilename == failingName { throw TerminalAttachmentError.unreadable }
                    uploaded.append(attachment.suggestedFilename)
                    return RemoteClipboardUpload(remotePath: "/tmp/\(attachment.suggestedFilename)", pastedPathToken: "/tmp/\(attachment.suggestedFilename)", mimeType: attachment.mimeType, sizeBytes: attachment.sizeBytes)
                }, remove: { [self] uploads in removed += uploads.map(\.remotePath) })
            }, submit: { [self] text, mode in
                if rejectSubmit { throw TerminalAttachmentError.unavailable }
                sent.append(text)
                sentActions.append(mode)
            }, canSubmit: { [self] in !rejectSubmit })
        }
    }
}
