import Combine
import XCTest
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif
@testable import VVTerm

@MainActor
final class TerminalComposerStoreTests: XCTestCase {
    func testNativePickerKeepsInputSuspendedUntilDismissalCompletes() {
        let store = Fixture().store()
        for source in [TerminalComposerStore.AttachmentSource.camera, .photos, .files] {
            store.attachmentSource = source
            store.attachmentPickerWillPresent()
            store.attachmentSource = nil
            XCTAssertTrue(store.isAttachmentPickerPresented)
            XCTAssertEqual(store.presentedAttachmentSource, source)
            store.attachmentPickerDidDismiss()
            XCTAssertFalse(store.isAttachmentPickerPresented)
        }
        store.attachmentSource = .paste
        store.attachmentPickerWillPresent()
        XCTAssertFalse(store.isAttachmentPickerPresented)
        XCTAssertNil(store.presentedAttachmentSource)
    }

    func testOnlyNativeAttachmentSourcesPresentAPicker() {
        let store = Fixture().store()
        XCTAssertFalse(store.isAttachmentPickerPresented)
        for source in [TerminalComposerStore.AttachmentSource.camera, .photos, .files] {
            store.attachmentSource = source
            XCTAssertTrue(store.isAttachmentPickerPresented)
        }
        store.attachmentSource = .paste
        XCTAssertFalse(store.isAttachmentPickerPresented,
                       "Paste must keep the current keyboard and terminal presentation.")
        store.attachmentSource = nil
        XCTAssertFalse(store.isAttachmentPickerPresented)
    }
    func testTextAndKeyActionsDoNotResolveAttachmentTransport() async {
        let fixture = Fixture()
        let store = fixture.store()
        store.setMode(.chat)
        store.draft = "echo hello"
        await finish(store) { store.send() }
        await finish(store) { store.send(action: .queue) }
        XCTAssertEqual(fixture.sent, ["echo hello", ""])
        XCTAssertEqual(fixture.routeResolutions, 0)
    }

    func testTextAndShortcutsWorkWithoutAnSSHAttachmentRoute() async {
        var sent: [String] = []
        var actions: [TerminalComposerSendAction] = []
        let store = TerminalComposerStore(resolveRoute: {
            throw TerminalAttachmentError.unavailable
        }, submit: { text, action in
            sent.append(text)
            actions.append(action)
        })
        store.setMode(.chat)
        store.draft = "echo hello"
        await finish(store) { store.send() }
        await finish(store) { store.send(action: .queue) }
        XCTAssertEqual(sent, ["echo hello", ""])
        XCTAssertEqual(actions, [.send, .queue])
        XCTAssertEqual(store.operation, .idle)
        let file = payload("file.txt")
        await finish(store) { store.load { [file] } }
        guard case .failed = store.operation else { return XCTFail("Files still need an upload route") }
        XCTAssertEqual(sent.count, 2)
    }

    func testTextStepsSurroundDraftWithoutChangingOrder() async {
        let fixture = Fixture()
        let store = fixture.store()
        store.setMode(.chat)
        store.draft = "draft"
        let action = TerminalComposerSendAction(steps: [.text("Review: "), .insertDraft, .text(" briefly"), .key(.enter, .none)])
        await finish(store) { store.send(action: action) }
        XCTAssertEqual(fixture.sent, ["draft"])
        XCTAssertEqual(fixture.sentActions, [action])
        XCTAssertEqual(store.draft, "")
    }

    func testEmptyChatCanSendEnterAndTab() async {
        let fixture = Fixture()
        let store = fixture.store()
        store.setMode(.chat)
        XCTAssertTrue(store.canSend)
        await finish(store) { store.send(action: .send) }
        await finish(store) { store.send(action: .queue) }
        XCTAssertEqual(fixture.sent, ["", ""])
        XCTAssertEqual(fixture.sentActions, [.send, .queue])
    }

    func testInsertOnlyClearsDraftWithoutAddingEnter() async {
        let fixture = Fixture()
        let store = fixture.store()
        store.setMode(.chat)
        store.draft = "draft"
        await finish(store) { store.send(action: .insert) }
        XCTAssertEqual(fixture.sent, ["draft"])
        XCTAssertEqual(fixture.sentActions, [.insert])
        XCTAssertEqual(store.draft, "")
    }

    func testKeyOnlyActionKeepsDraftAndPreparedAttachments() async throws {
        let fixture = Fixture()
        let store = fixture.store()
        store.setMode(.chat)
        store.draft = "keep"
        try store.add([payload("keep.png")])
        await finish(store)
        let action = TerminalComposerSendAction(steps: [.key(.escape, .none)])
        await finish(store) { store.send(action: action) }
        XCTAssertEqual(fixture.sent, [""])
        XCTAssertEqual(store.draft, "keep")
        XCTAssertEqual(store.attachments.count, 1)
        await finish(store) { store.send(action: .queue) }
        XCTAssertEqual(fixture.uploaded, ["keep.png"])
        XCTAssertEqual(fixture.sent.last, "keep /tmp/keep.png")
        XCTAssertTrue(fixture.removed.isEmpty)
    }

    func testFailedKeyOnlyActionKeepsPreparedAttachmentsForRetry() async throws {
        let fixture = Fixture()
        let store = fixture.store()
        store.setMode(.chat)
        try store.add([payload("keep.png")])
        await finish(store)
        fixture.rejectSubmit = true
        await finish(store) { store.send(action: .init(steps: [.key(.escape, .none)])) }
        XCTAssertTrue(fixture.removed.isEmpty)
        XCTAssertEqual(store.attachments.count, 1)
        fixture.rejectSubmit = false
        await finish(store) { store.send() }
        XCTAssertEqual(fixture.uploaded, ["keep.png"])
    }

    func testFailedCustomActionKeepsDraft() async {
        let fixture = Fixture()
        fixture.rejectSubmit = true
        let store = fixture.store()
        store.setMode(.chat)
        store.draft = "retry"
        await finish(store) { store.send(action: .queue) }
        XCTAssertEqual(store.draft, "retry")
        XCTAssertTrue(fixture.sent.isEmpty)
        if case .failed = store.operation {} else { XCTFail("Must report failure") }
    }

    func testTranscriptionStaysInChatDraftAndNeverSubmits() {
        let store = TerminalComposerStore(resolveRoute: { throw TerminalAttachmentError.unavailable }, submit: { _, _ in })
        store.setMode(.chat)
        store.draft = "Review"
        store.appendTranscription("  these files  ")
        XCTAssertEqual(store.draft, "Review these files")
        store.appendTranscription("   ")
        XCTAssertEqual(store.draft, "Review these files")
        XCTAssertEqual(store.operation, .idle)
        store.setMode(.direct)
        store.appendTranscription("late result")
        XCTAssertEqual(store.draft, "Review these files")
    }

    func testUploadIndicatorUsesAttachmentIdentityAndClearsWhenFinished() async throws {
        var finishUpload: CheckedContinuation<Void, Never>?
        let store = TerminalComposerStore(resolveRoute: {
            TerminalAttachmentRoute(upload: { payload in
                await withCheckedContinuation { finishUpload = $0 }
                return RemoteClipboardUpload(remotePath: "/tmp/file", pastedPathToken: "/tmp/file", mimeType: payload.mimeType, sizeBytes: payload.sizeBytes)
            }, remove: { _ in })
        }, submit: { _, _ in })
        store.setMode(.chat)
        let first = TerminalAttachmentPayload(data: Data([1]), contentType: .png, suggestedFilename: "same.png")
        let second = TerminalAttachmentPayload(data: Data([2]), contentType: .png, suggestedFilename: "same.png")
        try store.add([first, second])
        while finishUpload == nil { await Task.yield() }
        XCTAssertTrue(store.isUploading(first))
        XCTAssertFalse(store.isUploading(second))
        XCTAssertFalse(store.canSend)
        let firstFinish = finishUpload
        finishUpload = nil
        firstFinish?.resume()
        while finishUpload == nil { await Task.yield() }
        XCTAssertFalse(store.isUploading(first))
        XCTAssertTrue(store.isUploading(second))
        finishUpload?.resume()
        await finish(store)
        XCTAssertFalse(store.isUploading(second))
        XCTAssertTrue(store.canSend)
    }

    func testPayloadPreservesTypeFilenameAndUsesSafeExtension() {
        let image = ClipboardImagePayload(data: Data([1, 2]), mimeType: "image/png", utType: UTType.png.identifier, suggestedExtension: "png")
        let attachment = TerminalAttachmentPayload(image: image)
        XCTAssertEqual(attachment.sizeBytes, 2)
        XCTAssertEqual(attachment.contentType, .png)
        XCTAssertEqual(attachment.suggestedExtension, "png")
        let file = TerminalAttachmentPayload(data: Data(), contentType: .pdf, suggestedFilename: "../../report.PDF")
        XCTAssertEqual(file.suggestedFilename, "report.PDF")
        XCTAssertEqual(file.suggestedExtension, "PDF")
        XCTAssertEqual(TerminalAttachmentPayload(data: Data(), contentType: .pdf, suggestedFilename: "").suggestedFilename, "attachment.pdf")
        XCTAssertNotEqual(attachment.id, TerminalAttachmentPayload(image: image).id)
    }

    func testFileLoadingPreservesNamesBytesAndOrderAndRejectsFolders() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("report.pdf")
        let second = directory.appendingPathComponent("empty.txt")
        try Data([1, 2, 3]).write(to: first)
        try Data().write(to: second)
        let files = try await TerminalAttachmentLoader.files([first, second])
        XCTAssertEqual(files.map(\.suggestedFilename), ["report.pdf", "empty.txt"])
        XCTAssertEqual(files.map(\.sizeBytes), [3, 0])
        do {
            _ = try await TerminalAttachmentLoader.files([directory])
            XCTFail("Folder must fail")
        } catch { XCTAssertTrue(error is TerminalAttachmentError) }
    }

    #if os(iOS)
    func testCameraResultPreservesPhotoAndReportsCancelOrInvalidImage() throws {
        var result: Result<TerminalAttachmentPayload, Error>?
        var completions = 0
        let delegate = TerminalCameraPicker.Coordinator { value in result = value; completions += 1 }
        let picker = UIImagePickerController()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 8)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 12, height: 8))
        }
        delegate.imagePickerController(picker, didFinishPickingMediaWithInfo: [.originalImage: image])
        let payload = try XCTUnwrap(result).get()
        XCTAssertEqual(payload.contentType, .jpeg)
        XCTAssertEqual(UIImage(data: payload.data)?.cgImage?.width, image.cgImage?.width)
        XCTAssertEqual(UIImage(data: payload.data)?.cgImage?.height, image.cgImage?.height)
        XCTAssertTrue(payload.suggestedFilename.hasPrefix("camera-"))
        XCTAssertTrue(payload.suggestedFilename.hasSuffix(".jpg"))
        delegate.imagePickerControllerDidCancel(picker)
        XCTAssertNil(result)
        delegate.imagePickerController(picker, didFinishPickingMediaWithInfo: [:])
        XCTAssertThrowsError(try XCTUnwrap(result).get())
        XCTAssertEqual(completions, 3)
        XCTAssertFalse((Bundle.main.infoDictionary?["NSCameraUsageDescription"] as? String ?? "").isEmpty)
    }

    func testPlaceholderUsesEditorFontAndStaysVerticallyCentered() {
        let editor = ComposerTextView(frame: CGRect(x: 0, y: 0, width: 280, height: 44))
        for size: CGFloat in [17, 23, 31] {
            editor.font = .systemFont(ofSize: size)
            editor.setNeedsLayout()
            editor.layoutIfNeeded()
            let placeholder = editor.subviews.compactMap { $0 as? UILabel }.first
            XCTAssertNotNil(placeholder)
            XCTAssertEqual(placeholder?.font, editor.font)
            XCTAssertEqual(placeholder?.frame.midY ?? -1, editor.bounds.midY, accuracy: 0.5)
        }
        editor.text = "Draft"
        editor.setNeedsLayout()
        editor.layoutIfNeeded()
        XCTAssertTrue(editor.subviews.compactMap { $0 as? UILabel }.first?.isHidden == true)
    }

    func testNativeEditorAcceptsFilePasteWithoutInsertingLocalPath() {
        let previous = UIPasteboard.general.items
        defer { UIPasteboard.general.items = previous }
        let url = URL(fileURLWithPath: "/tmp/composer-file.txt")
        UIPasteboard.general.url = url
        let editor = ComposerTextView()
        var files: [URL] = []
        editor.onPasteAttachments = { _, urls in files = urls }
        XCTAssertTrue(editor.canPerformAction(#selector(ComposerTextView.paste(_:)), withSender: nil))
        editor.paste(nil)
        XCTAssertEqual(files, [url])
        XCTAssertTrue(editor.text.isEmpty)
    }

    func testNativeClipboardKeepsImageOrderAndMixedText() throws {
        let pasteboard = UIPasteboard.general
        let previous = pasteboard.items
        defer { pasteboard.items = previous }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let images = [1, 2].map { width in
            UIGraphicsImageRenderer(size: CGSize(width: width, height: 1), format: format).image { context in
                UIColor.red.setFill()
                context.fill(CGRect(x: 0, y: 0, width: width, height: 1))
            }
        }
        pasteboard.items = [
            [UTType.png.identifier: try XCTUnwrap(images[0].pngData()), UTType.utf8PlainText.identifier: "draft"],
            [UTType.png.identifier: try XCTUnwrap(images[1].pngData())]
        ]
        let snapshot = Clipboard.snapshot()
        XCTAssertEqual(snapshot.text, "draft")
        XCTAssertEqual(snapshot.attachments.count, 2)
        XCTAssertEqual(snapshot.attachments.compactMap { UIImage(data: $0.data)?.size.width }, [1, 2])
    }
    #endif

    func testOversizedFileIsRejectedBeforeReadingBytes() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data()))
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(TerminalAttachmentLimits.maximumBytes) + 1)
        try file.close()
        do {
            _ = try await TerminalAttachmentLoader.files([url])
            XCTFail("Oversized file must fail")
        } catch { XCTAssertTrue(error is TerminalAttachmentError) }
    }

    func testClipboardSnapshotRetainsMultipleAttachmentsAndText() {
        let first = TerminalAttachmentPayload(data: Data([1]), contentType: .png, suggestedFilename: "one.png")
        let second = TerminalAttachmentPayload(data: Data([2]), contentType: .jpeg, suggestedFilename: "two.jpg")
        let snapshot = ClipboardSnapshot(text: "draft", attachments: [first, second])
        XCTAssertEqual(snapshot.attachments.map(\.id), [first.id, second.id])
        XCTAssertTrue(snapshot.hasText)
        XCTAssertTrue(snapshot.hasImage)
        XCTAssertEqual(snapshot.image?.data, first.data)
        XCTAssertEqual(snapshot.text, "draft")
    }

    func testCompositionKeepsMultilineTextAndStablePathOrder() {
        XCTAssertEqual(TerminalComposerStore.compose(text: "", pathTokens: []), "")
        XCTAssertEqual(TerminalComposerStore.compose(text: "hello\nworld", pathTokens: []), "hello\nworld")
        XCTAssertEqual(TerminalComposerStore.compose(text: "", pathTokens: ["'a b'", "c"]), "'a b' c")
        XCTAssertEqual(TerminalComposerStore.compose(text: "review", pathTokens: ["one"]), "review one")
    }
}
