#if os(iOS)
import Foundation
import CoreGraphics
import Testing
@testable import VVTerm

extension TerminalKeyboardCoordinatorTests {
    @Suite(.serialized)
    struct Composer {
        @Test @MainActor
        func routeModalRetainsComposerUntilInputReturns() async {
            let pane = UUID(), other = UUID()
            let terminal = TerminalKeyboardInputSessionSpy()
            let composer = ComposerInputSpy()
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { _ in terminal }
            coordinator.inputModeProvider = { _ in .chat }
            coordinator.setActivePane(pane)
            coordinator.setViewActive(true)
            coordinator.setWindowAttached(true, for: pane)
            coordinator.setPaneInputEligible(true, for: pane)
            coordinator.registerComposerInput(composer, for: pane)
            await drainMainQueue()

            coordinator.deactivateInputImmediately(reason: .routeModal)
            await drainMainQueue()
            #expect(!composer.active)
            #expect(coordinator.isComposerVisible(for: pane))

            coordinator.setActivePane(pane)
            coordinator.setViewActive(true)
            coordinator.activeTerminalContentDidBecomeVisible(for: pane)
            await drainMainQueue()
            #expect(composer.active)
            #expect(coordinator.isComposerVisible(for: pane))

            coordinator.deactivateInputImmediately(reason: .routeModal)
            coordinator.setActivePane(other)
            coordinator.setViewActive(true)
            await drainMainQueue()
            #expect(!coordinator.isComposerVisible(for: pane))
        }

        @Test @MainActor
        func pasteOnlyEditsTheEligibleChatPane() async {
            let pane = UUID(), other = UUID()
            let terminal = TerminalKeyboardInputSessionSpy()
            let editor = ComposerInputSpy()
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { _ in terminal }
            coordinator.inputModeProvider = { _ in .chat }
            coordinator.setActivePane(pane)
            coordinator.setViewActive(true)
            coordinator.setWindowAttached(true, for: pane)
            coordinator.setPaneInputEligible(true, for: pane)
            coordinator.registerComposerInput(editor, for: pane)
            await drainMainQueue()
            coordinator.insertComposerText("paste", for: pane)
            #expect(editor.insertedText == "paste")
            coordinator.insertComposerText("wrong pane", for: other)
            coordinator.setPaneInputEligible(false, for: pane)
            coordinator.insertComposerText("disconnected", for: pane)
            #expect(editor.insertedText == "paste")
            coordinator.setPaneInputEligible(true, for: pane)
            coordinator.inputModeProvider = { _ in .direct }
            coordinator.insertComposerText("normal", for: pane)
            #expect(editor.insertedText == "paste")
        }

        @Test @MainActor
        func tabTransferAcquiresIncomingEditorBeforeReleasingOutgoingEditor() async {
            let first = UUID(), second = UUID()
            let terminal = TerminalKeyboardInputSessionSpy()
            let outgoing = ComposerInputSpy(), incoming = ComposerInputSpy()
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { _ in terminal }
            coordinator.inputModeProvider = { _ in .chat }
            for pane in [first, second] {
                coordinator.setPaneInputEligible(true, for: pane)
                coordinator.setWindowAttached(true, for: pane)
            }
            coordinator.setActivePane(first)
            coordinator.setViewActive(true)
            coordinator.registerComposerInput(outgoing, for: first)
            coordinator.registerComposerInput(incoming, for: second)
            await drainMainQueue()
            var events: [String] = []
            outgoing.onSetInput = { active in if !active { events.append("release") } }
            incoming.onSetInput = { active in if active { events.append("acquire") } }
            coordinator.setActivePane(second)
            await drainMainQueue()
            #expect(events.prefix(2).elementsEqual(["acquire", "release"]))
        }

        @Test(arguments: [false, true]) @MainActor
        func nativeDismissalKeepsChatHiddenUntilExplicitShow(hardwareConnectsAfterHide: Bool) async {
            let pane = UUID()
            let terminal = TerminalKeyboardInputSessionSpy()
            let composer = ComposerInputSpy()
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { _ in terminal }
            coordinator.inputModeProvider = { _ in .chat }
            coordinator.setActivePane(pane)
            coordinator.setViewActive(true)
            coordinator.setWindowAttached(true, for: pane)
            coordinator.setPaneInputEligible(true, for: pane)
            coordinator.registerComposerInput(composer, for: pane)
            await drainMainQueue()
            terminal.snapshot.screenFrame = CGRect(x: 0, y: 0, width: 1024, height: 1000)
            terminal.snapshot.isSoftwareInputActive = false
            terminal.snapshot.isSoftwareKeyboardSuppressed = true
            coordinator.keyboardUITestReceiveKeyboardEndFrame(CGRect(x: 0, y: 700, width: 1024, height: 300), isLocal: true)
            #expect(coordinator.isSoftwareKeyboardVisible)
            composer.active = false // UIKit may resign before it sends the hidden frame.
            coordinator.keyboardUITestReceiveKeyboardEndFrame(CGRect(x: 0, y: 1000, width: 1024, height: 300), isLocal: true)
            coordinator.keyboardUITestReceiveSoftwareKeyboardHidden()
            await drainMainQueue()
            #expect(!composer.active) // A geometry update must not reopen the keyboard.
            try? await Task.sleep(for: .milliseconds(1100))
            await drainMainQueue()
            #expect(coordinator.isUserHidden)
            #expect(composer.keyboardHidden)
            if hardwareConnectsAfterHide {
                terminal.snapshot.hasHardwareKeyboardAttached = true
                coordinator.hardwareKeyboardAttachmentDidChange(for: pane)
            }
            coordinator.composerInputAvailabilityDidChange()
            await drainMainQueue()
            #expect(coordinator.isUserHidden)
            #expect(composer.keyboardHidden)
            coordinator.userRequestedShow()
            await drainMainQueue()
            #expect(!composer.keyboardHidden)
        }

        @Test @MainActor
        func hardwareAttachmentPreservesNativeChatKeyboardPresentation() async {
            let pane = UUID()
            let terminal = TerminalKeyboardInputSessionSpy()
            let composer = ComposerInputSpy()
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { _ in terminal }
            coordinator.inputModeProvider = { _ in .chat }
            coordinator.setActivePane(pane)
            coordinator.setViewActive(true)
            coordinator.setWindowAttached(true, for: pane)
            coordinator.setPaneInputEligible(true, for: pane)
            coordinator.registerComposerInput(composer, for: pane)
            await drainMainQueue()
            terminal.snapshot.screenFrame = CGRect(x: 0, y: 0, width: 1024, height: 1000)
            terminal.snapshot.isSoftwareKeyboardSuppressed = true
            let frame = CGRect(x: 0, y: 700, width: 1024, height: 300)
            coordinator.keyboardUITestReceiveKeyboardEndFrame(frame, isLocal: true)

            terminal.snapshot.hasHardwareKeyboardAttached = true
            coordinator.hardwareKeyboardAttachmentDidChange(for: pane)
            await drainMainQueue()

            #expect(coordinator.softwareKeyboardEndFrame == frame)
            #expect(coordinator.isSoftwareKeyboardVisible)
            #expect(composer.active)
        }

        enum NativeHideInterruption: CaseIterable {
            case picker, scene, hardwareKeyboard, returningFrame, explicitShow, replacement, modeChange
        }

        @Test(arguments: NativeHideInterruption.allCases) @MainActor
        func interruptedChatHideDoesNotBecomeUserDismissal(_ interruption: NativeHideInterruption) async {
            let pane = UUID()
            let terminal = TerminalKeyboardInputSessionSpy()
            let composer = ComposerInputSpy()
            let replacement = ComposerInputSpy()
            let coordinator = makeTerminalKeyboardCoordinator()
            var mode = TerminalInputMode.chat
            coordinator.terminalProvider = { _ in terminal }
            coordinator.inputModeProvider = { _ in mode }
            coordinator.setActivePane(pane)
            coordinator.setViewActive(true)
            coordinator.setWindowAttached(true, for: pane)
            coordinator.setPaneInputEligible(true, for: pane)
            coordinator.registerComposerInput(composer, for: pane)
            await drainMainQueue()
            terminal.snapshot.screenFrame = CGRect(x: 0, y: 0, width: 1024, height: 1000)
            let frame = CGRect(x: 0, y: 700, width: 1024, height: 300)
            coordinator.keyboardUITestReceiveKeyboardEndFrame(frame, isLocal: true)
            coordinator.keyboardUITestReceiveSoftwareKeyboardHidden()
            switch interruption {
            case .picker:
                composer.allowsComposerFocus = false
                coordinator.composerInputAvailabilityDidChange()
            case .scene:
                coordinator.activeTerminalSceneWillDeactivate(for: pane)
            case .hardwareKeyboard:
                terminal.snapshot.hasHardwareKeyboardAttached = true
            case .returningFrame:
                coordinator.keyboardUITestReceiveKeyboardEndFrame(frame, isLocal: true)
            case .explicitShow:
                coordinator.userRequestedShow()
            case .replacement:
                coordinator.registerComposerInput(replacement, for: pane)
            case .modeChange:
                mode = .direct
                coordinator.composerModeDidChange(for: pane)
            }
            try? await Task.sleep(for: .milliseconds(1100))
            await drainMainQueue()
            #expect(!coordinator.isUserHidden)
            if interruption == .replacement { #expect(replacement.active) }
        }

        @Test @MainActor
        func systemOverlayPreservesChatKeyboardPresentation() async {
            let pane = UUID()
            let terminal = TerminalKeyboardInputSessionSpy()
            let composer = ComposerInputSpy()
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { _ in terminal }
            coordinator.inputModeProvider = { _ in .chat }
            coordinator.setActivePane(pane)
            coordinator.setViewActive(true)
            coordinator.setWindowAttached(true, for: pane)
            coordinator.setPaneInputEligible(true, for: pane)
            coordinator.registerComposerInput(composer, for: pane)
            await drainMainQueue()
            let frame = CGRect(x: 0, y: 700, width: 400, height: 300)
            terminal.snapshot.screenFrame = CGRect(x: 0, y: 0, width: 400, height: 1000)
            coordinator.keyboardUITestReceiveKeyboardEndFrame(frame, isLocal: true)
            coordinator.activeTerminalSceneWillDeactivate(for: pane)
            await drainMainQueue()
            #expect(coordinator.softwareKeyboardEndFrame == frame)
            #expect(coordinator.isComposerVisible(for: pane))
            #expect(composer.active)
            terminal.snapshot.windowIsKey = false
            coordinator.activeTerminalSceneDidActivate(for: pane)
            await drainMainQueue()
            #expect(!coordinator.activeTerminalSceneIsForeground)
            #expect(composer.active)
            #expect(coordinator.softwareKeyboardEndFrame == frame)
            terminal.snapshot.windowIsKey = true
            coordinator.activeTerminalWindowDidBecomeKey(for: pane)
            coordinator.activeTerminalSceneDidActivate(for: pane)
            await drainMainQueue()
            #expect(coordinator.activeTerminalSceneIsForeground)
            #expect(coordinator.softwareKeyboardEndFrame == frame)
            #expect(composer.active)
            #expect(terminal.rebuildCount == 0)
        }

        @Test @MainActor
        func terminalTapDismissesChatUntilExplicitFocusReturns() async {
            let pane = UUID()
            let terminal = TerminalKeyboardInputSessionSpy()
            let composer = ComposerInputSpy()
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { _ in terminal }
            coordinator.inputModeProvider = { _ in .chat }
            coordinator.setActivePane(pane)
            coordinator.setViewActive(true)
            coordinator.setWindowAttached(true, for: pane)
            coordinator.setPaneInputEligible(true, for: pane)
            coordinator.registerComposerInput(composer, for: pane)
            await drainMainQueue()

            coordinator.directTouchOnTerminal(isFocusTap: true)
            await drainMainQueue()
            #expect(coordinator.isUserHidden)
            #expect(composer.keyboardHidden)
            #expect(coordinator.isComposerVisible(for: pane))
            #expect(coordinator.canSubmitComposedInput(for: pane))

            coordinator.composerInputAvailabilityDidChange()
            coordinator.activeTerminalSceneWillDeactivate(for: pane)
            coordinator.activeTerminalSceneDidActivate(for: pane)
            coordinator.directTouchOnTerminal(isFocusTap: true)
            await drainMainQueue()
            #expect(coordinator.isUserHidden)
            #expect(composer.keyboardHidden)

            coordinator.userRequestedShow()
            await drainMainQueue()
            #expect(!coordinator.isUserHidden)
            #expect(composer.active && !composer.keyboardHidden)

            // An active editor with a hardware keyboard still needs a Show command.
            coordinator.userRequestedKeyboardCommand()
            #expect(!coordinator.isUserHidden)
            terminal.snapshot.screenFrame = CGRect(x: 0, y: 0, width: 400, height: 1000)
            coordinator.keyboardUITestReceiveKeyboardEndFrame(CGRect(x: 0, y: 700, width: 400, height: 300), isLocal: true)
            coordinator.userRequestedKeyboardCommand()
            await drainMainQueue()
            #expect(coordinator.isUserHidden)
            coordinator.userRequestedKeyboardCommand()
            await drainMainQueue()
            #expect(!coordinator.isUserHidden)
            coordinator.setFindNavigatorActive(true, for: pane)
            await drainMainQueue()
            coordinator.userRequestedKeyboardCommand()
            #expect(!coordinator.isUserHidden)
        }
    }
}
#endif
