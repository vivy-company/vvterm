#if os(iOS)
import Testing
import UIKit
@testable import VVTerm

@Suite(.serialized)
@MainActor
struct TerminalSelectionDisplayInteractionTests {
    private func makeTerminal(_ runtime: GhosttyRuntime) throws -> GhosttyTerminalView {
        GhosttyTerminalView(
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            worktreePath: FileManager.default.currentDirectoryPath,
            ghosttyApp: try #require(runtime.app), appWrapper: runtime,
            terminalAccessoryInputSnapshot: TerminalAccessoryInputSnapshot(
                profile: .defaultValue(lastWriterDeviceId: "selection-display-test"),
                showsDismissKeyboardButton: true
            ), useCustomIO: true
        )
    }

    @Test
    func clearingSelectionDefersDisplayChangesAndChecksCurrentSelection() async throws {
        guard #available(iOS 17.0, *) else { return }
        let runtime = GhosttyRuntime()
        defer { runtime.cleanup() }
        let terminal = try makeTerminal(runtime)
        defer { terminal.cleanup() }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(terminal)
        window.isHidden = false
        defer { window.isHidden = true }
        let display = try #require(terminal.imeProxyTextView.interactions.compactMap {
            $0 as? TerminalSelectionDisplayInteraction
        }.first)
        func select() throws {
            terminal.nativeSelectionLifecycle.beginInteraction(restoreTerminalInput: false)
            terminal.refreshNativeSelectionSnapshot()
            let range = (terminal.nativeSelectionSnapshot.text as NSString).range(of: "first")
            try #require(range.location != NSNotFound)
            try #require(terminal.applyNativeSelectionRange(range, anchor: nil))
            _ = terminal.nativeSelectionLifecycle.endInteraction()
        }
        func nextMainQueueTurn() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }

        try #require(await terminal.receiveTerminalOutput(Data("first".utf8)))
        try select()
        await nextMainQueueTurn()
        try #require(display.isActivated)
        terminal.clearNativeSelectionStateForTerminalInput()
        #expect(terminal.nativeSelectedRange == nil)
        #expect(display.isActivated)
        try select()
        await nextMainQueueTurn()
        #expect(display.isActivated)
        terminal.pauseRendering()
        terminal.clearNativeSelectionStateForTerminalInput()
        await nextMainQueueTurn()
        #expect(display.isActivated)
        terminal.resumeRendering()
        await nextMainQueueTurn()
        #expect(!display.isActivated)

        try select()
        terminal.cleanup()
        await nextMainQueueTurn()
        #expect(display.view == nil)
    }

    @Test
    func laterUIKitUpdatesCannotShowOffscreenHandles() throws {
        guard #available(iOS 17.0, *) else { return }
        let runtime = GhosttyRuntime()
        defer { runtime.cleanup() }
        let terminal = try makeTerminal(runtime)
        defer { terminal.cleanup() }
        let display = try #require(terminal.imeProxyTextView.interactions.compactMap {
            $0 as? UITextSelectionDisplayInteraction
        }.first)
        for (startVisible, endVisible) in [(true, false), (false, true), (false, false), (true, true)] {
            terminal.nativeSelectionSnapshot = TerminalNativeTextSnapshot(
                lines: ["first", "last"], cellSize: .init(width: 10, height: 20), columns: 5,
                selectionStartIsVisible: startVisible, selectionEndIsVisible: endVisible
            )
            _ = terminal.nativeSelectionLifecycle.setProjection(.visible(NSRange(location: 0, length: 5)))
            display.isActivated = true
            display.layoutManagedSubviews()
            for (visible, handle) in zip([startVisible, endVisible], display.handleViews) {
                // A deferred UIKit pass can change visibility after our layout call.
                handle.isHidden = false
                #expect((handle.layer.mask == nil) == visible)
                if let mask = handle.layer.mask {
                    #expect(mask.contents == nil)
                    #expect(mask.backgroundColor == nil)
                    #expect(mask.sublayers == nil)
                }
                handle.isHidden = true
                #expect(handle.isHidden)
            }
        }
    }
}
#endif
