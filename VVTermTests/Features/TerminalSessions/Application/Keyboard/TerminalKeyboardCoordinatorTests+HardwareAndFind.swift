#if os(iOS)
import Combine
import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import VVTerm

extension TerminalKeyboardCoordinatorTests {
    @Suite(.serialized)
    struct HardwareAndFind {
        @Test
        @MainActor
        func hardwareHideKeepsExplicitShowIntent() async {
            let paneID = UUID()
            let session = TerminalKeyboardInputSessionSpy()
            session.snapshot.hasHardwareKeyboardAttached = true
            session.snapshot.screenFrame = CGRect(x: 0, y: 0, width: 1024, height: 1000)
            let events = TerminalKeyboardCoordinatorEventSourceSpy()
            let coordinator = TerminalKeyboardCoordinator(keyboardEventSource: events, lifecycleLoggingEnabled: false)
            coordinator.terminalProvider = { _ in session }
            coordinator.setActivePane(paneID)
            coordinator.setPaneInputEligible(true, for: paneID)
            coordinator.setWindowAttached(true, for: paneID)
            coordinator.setViewActive(true)
            await drainMainQueue()
            coordinator.userRequestedShow()
            await drainMainQueue()
            events.send(.frameChanged(CGRect(x: 0, y: 700, width: 1024, height: 300)))
            session.resetCommands()
            events.send(.hidden)
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            await drainMainQueue()
            #expect(!coordinator.isUserHidden)
            #expect(!session.snapshot.isKeyboardInBrowseMode)
            #expect(session.snapshot.isSoftwareInputActive)
            #expect(session.accessorySuppressionRequests.last == true)
            #expect(session.rebuildCount == 0)
        }

        @Test
        @MainActor
        func delayedHardwareAttachmentClearsObservedHideAndKeepsInput() async {
            let paneID = UUID()
            let session = TerminalKeyboardInputSessionSpy()
            session.snapshot.screenFrame = CGRect(x: 0, y: 0, width: 1024, height: 1000)
            let events = TerminalKeyboardCoordinatorEventSourceSpy()
            let coordinator = TerminalKeyboardCoordinator(keyboardEventSource: events, lifecycleLoggingEnabled: false)
            coordinator.terminalProvider = { _ in session }
            coordinator.setActivePane(paneID)
            coordinator.setPaneInputEligible(true, for: paneID)
            coordinator.setWindowAttached(true, for: paneID)
            coordinator.setViewActive(true)
            await drainMainQueue()
            events.send(.frameChanged(CGRect(x: 0, y: 700, width: 1024, height: 300)))
            events.send(.hidden)
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            await drainMainQueue()
            #expect(coordinator.isUserHidden)

            session.snapshot.hasHardwareKeyboardAttached = true
            coordinator.hardwareKeyboardAttachmentDidChange(for: paneID)
            await drainMainQueue()
            #expect(!coordinator.isUserHidden)
            #expect(!session.snapshot.isKeyboardInBrowseMode)
            #expect(session.snapshot.isSoftwareInputActive)
            #expect(session.snapshot.isSoftwareKeyboardSuppressed)
            #expect(session.forceSoftwareKeyboardCount == 0)
        }

        @Test
        @MainActor
        func hardwareAttachmentPreservesExplicitUserHide() async {
            let paneID = UUID()
            let session = TerminalKeyboardInputSessionSpy()
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { _ in session }
            coordinator.setActivePane(paneID)
            coordinator.setPaneInputEligible(true, for: paneID)
            coordinator.setWindowAttached(true, for: paneID)
            coordinator.setViewActive(true)
            await drainMainQueue()
            coordinator.userRequestedHide()
            await drainMainQueue()
            session.snapshot.hasHardwareKeyboardAttached = true
            coordinator.hardwareKeyboardAttachmentDidChange(for: paneID)
            await drainMainQueue()
            #expect(coordinator.isUserHidden)
            #expect(session.snapshot.isKeyboardInBrowseMode)
            #expect(session.snapshot.isSoftwareInputActive)
        }

        @Test
        @MainActor
        func hardwareSuppressionClearsStaleDockedKeyboardPresentationWithoutReload() async {
            let paneId = UUID()
            let session = TerminalKeyboardInputSessionSpy()
            session.snapshot.keyboardLayoutFrame = CGRect(
                x: 0,
                y: 700,
                width: 1_024,
                height: 300
            )
            session.snapshot.screenFrame = CGRect(x: 0, y: 0, width: 1_024, height: 1_000)
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { requestedPaneId in
                requestedPaneId == paneId ? session : nil
            }
            coordinator.setActivePane(paneId)
            coordinator.setViewActive(true)
            coordinator.setPaneInputEligible(true, for: paneId)
            coordinator.setWindowAttached(true, for: paneId)
            await drainMainQueue()
            coordinator.keyboardUITestSetSoftwareKeyboardEndFrame(
                CGRect(x: 0, y: 700, width: 1_024, height: 300)
            )
            #expect(coordinator.isSoftwareKeyboardVisible)
    
            session.resetCommands()
            session.snapshot.isSoftwareKeyboardSuppressed = true
            coordinator.keyboardUITestReceiveKeyboardEndFrame(
                CGRect(x: 0, y: 700, width: 1_024, height: 300),
                isLocal: true
            )
            await drainMainQueue()
    
            #expect(coordinator.isSoftwareKeyboardVisible == false)
            #expect(session.accessoryReloadCount == 0)
            #expect(coordinator.keyboardUITestPresentationVerificationPending == false)
        }
    
        @Test
        func keyboardNotificationsRejectFramesFromAnotherScreen() {
            let activeScreen = NSObject()
            let otherScreen = NSObject()
    
            #expect(TerminalKeyboardCoordinator.keyboardNotificationMatchesActiveScreen(
                sourceScreenIdentifier: nil,
                activeScreenIdentifier: ObjectIdentifier(activeScreen)
            ))
            #expect(TerminalKeyboardCoordinator.keyboardNotificationMatchesActiveScreen(
                sourceScreenIdentifier: ObjectIdentifier(activeScreen),
                activeScreenIdentifier: ObjectIdentifier(activeScreen)
            ))
            #expect(!TerminalKeyboardCoordinator.keyboardNotificationMatchesActiveScreen(
                sourceScreenIdentifier: ObjectIdentifier(otherScreen),
                activeScreenIdentifier: ObjectIdentifier(activeScreen)
            ))
        }
    
        @Test
        @MainActor
        func suppressedKeyboardInputViewUsesSelfSizingWithoutRequiredHeightConstraint() {
            let inputView = TerminalSuppressedKeyboardInputView()
    
            #expect(inputView.allowsSelfSizing)
            #expect(inputView.constraints.isEmpty)
            #expect(inputView.intrinsicContentSize == .zero)
            #expect(inputView.systemLayoutSizeFitting(.zero) == .zero)
        }
    
        @Test
        @MainActor
        func findUpdateFromInactivePaneDoesNotReleaseActiveTerminal() async {
            let activePaneId = UUID()
            let backgroundPaneId = UUID()
            let session = TerminalKeyboardInputSessionSpy()
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { requestedPaneId in
                requestedPaneId == activePaneId ? session : nil
            }
            coordinator.setActivePane(activePaneId)
            coordinator.setViewActive(true)
            coordinator.setPaneInputEligible(true, for: activePaneId)
            coordinator.setWindowAttached(true, for: activePaneId)
            await drainMainQueue()
            session.resetCommands()
    
            coordinator.setFindNavigatorActive(true, for: backgroundPaneId)
            await drainMainQueue()
    
            #expect(session.releaseCount == 0)
            #expect(session.snapshot.isSoftwareInputActive)
        }
    
        @Test
        @MainActor
        func obsoleteCompletionDoesNotReacquireOldTerminalOrExceedNewPaneBudget() async {
            let originalPaneId = UUID()
            let nextPaneId = UUID()
            let originalSession = TerminalKeyboardInputSessionSpy()
            originalSession.completesRebuildImmediately = false
            let nextSession = TerminalKeyboardInputSessionSpy()
            nextSession.snapshot.isFirstResponder = false
            nextSession.snapshot.isSoftwareInputActive = false
            nextSession.acquireResults = [false, false, true]
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { requestedPaneId in
                switch requestedPaneId {
                case originalPaneId: originalSession
                case nextPaneId: nextSession
                default: nil
                }
            }
            coordinator.setActivePane(originalPaneId)
            coordinator.setViewActive(true)
            coordinator.setPaneInputEligible(true, for: originalPaneId)
            coordinator.setWindowAttached(true, for: originalPaneId)
            coordinator.setPaneInputEligible(true, for: nextPaneId)
            coordinator.setWindowAttached(true, for: nextPaneId)
            await drainMainQueue()
    
            coordinator.directTouchOnTerminal()
            await drainMainQueue()
            #expect(originalSession.rebuildCount == 1)
    
            coordinator.setActivePane(nextPaneId)
            originalSession.completeNextRebuild()
            await drainMainQueue()
            await drainMainQueue()
            await drainMainQueue()
    
            #expect(originalSession.acquireCount == 0)
            // The new ownership session gets one ordinary acquisition plus two
            // capped repair attempts. The obsolete completion must not add a
            // fourth attempt or reacquire the old terminal.
            #expect(nextSession.acquireCount == 3)
            #expect(nextSession.snapshot.isSoftwareInputActive)
            #expect(coordinator.keyboardUITestPresentationVerificationPending)
        }
    }
}
#endif
