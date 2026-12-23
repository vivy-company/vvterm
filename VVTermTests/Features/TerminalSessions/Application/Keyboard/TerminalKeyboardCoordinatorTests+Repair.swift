#if os(iOS)
import Combine
import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import VVTerm

extension TerminalKeyboardCoordinatorTests {
    @Suite(.serialized)
    struct Repair {
        @Test
        @MainActor
        func routeModalReturnRestoresTypingWithOneInputSessionReset() async {
            let paneId = UUID()
            let session = TerminalKeyboardInputSessionSpy()
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { $0 == paneId ? session : nil }
            coordinator.setActivePane(paneId)
            coordinator.setViewActive(true)
            coordinator.setPaneInputEligible(true, for: paneId)
            coordinator.setWindowAttached(true, for: paneId)
            await drainMainQueue()
            coordinator.deactivateInputImmediately(reason: .routeModal)
            #expect(coordinator.inputDeactivationRecoveryIsPending(for: paneId))
            session.resetCommands()
            coordinator.setActivePane(paneId)
            coordinator.setViewActive(true)
            coordinator.activeTerminalContentDidBecomeVisible(for: paneId)
            await drainMainQueue()
            #expect(session.rebuildCount == 1)
            #expect(!coordinator.isUserHidden)
            coordinator.activeTerminalContentDidBecomeVisible(for: paneId)
            await drainMainQueue()
            #expect(session.rebuildCount == 1)
        }

        @Test
        @MainActor
        func routeModalReleasesInputBeforeFirstScheduledSync() async {
            let paneId = UUID()
            let session = TerminalKeyboardInputSessionSpy()
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { $0 == paneId ? session : nil }
            coordinator.setActivePane(paneId)
            coordinator.setViewActive(true)
            coordinator.setPaneInputEligible(true, for: paneId)
            coordinator.setWindowAttached(true, for: paneId)
            coordinator.deactivateInputImmediately(reason: .routeModal)
            #expect(!session.snapshot.isFirstResponder)
            #expect(!session.snapshot.isSoftwareInputActive)
            #expect(!session.inputAcquisitionAllowed)
            await drainMainQueue()
            #expect(session.acquireCount == 0)
        }

        @Test
        @MainActor
        func terminalReplacementReconcilesNewOwnerAndCancelsOldVerification() async {
            let paneId = UUID()
            let originalSession = TerminalKeyboardInputSessionSpy()
            let replacementSession = TerminalKeyboardInputSessionSpy()
            replacementSession.snapshot.windowAttached = false
            replacementSession.snapshot.windowIsKey = false
            replacementSession.snapshot.isFirstResponder = false
            replacementSession.snapshot.isSoftwareInputActive = false
            var providedSession = originalSession
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { requestedPaneId in
                requestedPaneId == paneId ? providedSession : nil
            }
            coordinator.setActivePane(paneId)
            coordinator.setViewActive(true)
            coordinator.setPaneInputEligible(true, for: paneId)
            coordinator.setWindowAttached(true, for: paneId)
            await drainMainQueue()
    
            coordinator.userRequestedHide()
            await drainMainQueue()
            originalSession.resetCommands()
    
            coordinator.userRequestedShow()
            await drainMainQueue()
    
            #expect(originalSession.forceSoftwareKeyboardCount == 1)
            #expect(coordinator.keyboardUITestPresentationVerificationPending)
    
            providedSession = replacementSession
            coordinator.setWindowAttached(false, for: paneId)
            coordinator.terminalProviderIdentityDidChange(for: paneId)
            await drainMainQueue()
    
            #expect(replacementSession.acquireCount == 0)
            #expect(replacementSession.forceSoftwareKeyboardCount == 0)
            #expect(replacementSession.rebuildCount == 0)
            #expect(!coordinator.keyboardUITestPresentationVerificationPending)
    
            replacementSession.snapshot.windowAttached = true
            replacementSession.snapshot.windowIsKey = true
            coordinator.setWindowAttached(true, for: paneId)
            await drainMainQueue()
    
            #expect(replacementSession.acquireCount == 1)
            #expect(replacementSession.forceSoftwareKeyboardCount == 0)
            #expect(replacementSession.rebuildCount == 0)
            #expect(coordinator.keyboardUITestPresentationVerificationPending)
    
            coordinator.keyboardUITestSetSoftwareKeyboardEndFrame(
                CGRect(x: 0, y: 700, width: 1_024, height: 300)
            )
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            await drainMainQueue()
            await drainMainQueue()
    
            #expect(!coordinator.keyboardUITestPresentationVerificationPending)
            #expect(originalSession.forceSoftwareKeyboardCount == 1)
            #expect(originalSession.rebuildCount == 0)
            #expect(originalSession.accessorySuppressionRequests.isEmpty)
            #expect(replacementSession.acquireCount == 1)
            #expect(replacementSession.forceSoftwareKeyboardCount == 0)
            #expect(replacementSession.rebuildCount == 0)
            #expect(replacementSession.accessorySuppressionRequests == [false])
        }
    
        @Test(arguments: [false, true])
        @MainActor
        func explicitShowOnlyRebuildsAfterFailedPresentation(hardwareAttached: Bool) async {
            let paneId = UUID()
            let session = TerminalKeyboardInputSessionSpy()
            session.snapshot.hasHardwareKeyboardAttached = hardwareAttached
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { requestedPaneId in
                requestedPaneId == paneId ? session : nil
            }
            coordinator.setActivePane(paneId)
            coordinator.setViewActive(true)
            coordinator.setPaneInputEligible(true, for: paneId)
            coordinator.setWindowAttached(true, for: paneId)
            await drainMainQueue()
    
            coordinator.userRequestedHide()
            await drainMainQueue()
            session.resetCommands()
    
            coordinator.userRequestedShow()
            await drainMainQueue()
    
            #expect(session.acquireCount == 0)
            #expect(session.forceSoftwareKeyboardCount == 1)
            #expect(coordinator.keyboardUITestPresentationVerificationPending)
            #expect(session.rebuildCount == 0)

            // UIKit accepted the responder but never showed a keyboard.
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            await drainMainQueue()
            #expect(session.rebuildCount == (hardwareAttached ? 0 : 1))
            #expect(session.forceSoftwareKeyboardCount == 2)
        }
    
        @Test
        @MainActor
        func explicitShowRepairsUnexpectedlyMissingKeyboardImmediately() async {
            let paneId = UUID()
            let session = TerminalKeyboardInputSessionSpy()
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
            coordinator.keyboardUITestSetSoftwareKeyboardEndFrame(nil)
            session.resetCommands()
    
            coordinator.userRequestedShow()
            await drainMainQueue()
    
            #expect(session.forceSoftwareKeyboardCount == 1)
            #expect(session.rebuildCount == 1)
            #expect(coordinator.keyboardUITestPresentationVerificationPending)
            #expect(session.accessorySuppressionRequests.isEmpty)
    
            coordinator.keyboardUITestSetSoftwareKeyboardEndFrame(
                CGRect(x: 0, y: 700, width: 1_024, height: 300)
            )
    
            #expect(!coordinator.keyboardUITestPresentationVerificationPending)
            #expect(session.rebuildCount == 1)
            #expect(session.accessorySuppressionRequests == [false])
        }
    
        @Test
        @MainActor
        func explicitRepairRetriesWhenResponderReacquisitionFails() async {
            let paneId = UUID()
            let session = TerminalKeyboardInputSessionSpy()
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
            coordinator.keyboardUITestSetSoftwareKeyboardEndFrame(nil)
            session.resetCommands()
            session.forceSoftwareKeyboardResults = [false, true]
    
            coordinator.userRequestedShow()
            await drainMainQueue()
            await drainMainQueue()
    
            #expect(session.rebuildCount == 1)
            #expect(session.forceSoftwareKeyboardCount == 2)
            #expect(session.snapshot.isSoftwareInputActive)
            #expect(coordinator.keyboardUITestPresentationVerificationPending)
        }
    
        @Test
        @MainActor
        func explicitReacquisitionFailuresStopAtAttemptLimit() async {
            let paneId = UUID()
            let session = TerminalKeyboardInputSessionSpy()
            session.forceSoftwareKeyboardResults = [false, false, true]
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { requestedPaneId in
                requestedPaneId == paneId ? session : nil
            }
            coordinator.setActivePane(paneId)
            coordinator.setViewActive(true)
            coordinator.setPaneInputEligible(true, for: paneId)
            coordinator.setWindowAttached(true, for: paneId)
            await drainMainQueue()
    
            session.resetCommands()
            coordinator.userRequestedShow()
            await drainMainQueue()
            await drainMainQueue()
            await drainMainQueue()
    
            #expect(session.rebuildCount == 1)
            #expect(session.forceSoftwareKeyboardCount == 2)
            #expect(!session.snapshot.isSoftwareInputActive)
            #expect(!coordinator.keyboardUITestPresentationVerificationPending)
            #expect(session.accessorySuppressionRequests == [true])
        }
    
        @Test
        @MainActor
        func automaticReacquisitionFailuresStopAtAttemptLimit() async {
            let paneId = UUID()
            let session = TerminalKeyboardInputSessionSpy()
            session.acquireResults = [false, false, true]
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { requestedPaneId in
                requestedPaneId == paneId ? session : nil
            }
            coordinator.setActivePane(paneId)
            coordinator.setViewActive(true)
            coordinator.setPaneInputEligible(true, for: paneId)
            coordinator.setWindowAttached(true, for: paneId)
            await drainMainQueue()
            session.resetCommands()
    
            coordinator.directTouchOnTerminal()
            await drainMainQueue()
            await drainMainQueue()
            await drainMainQueue()
    
            #expect(session.rebuildCount == 1)
            #expect(session.acquireCount == 2)
            #expect(!session.snapshot.isSoftwareInputActive)
            #expect(!coordinator.keyboardUITestPresentationVerificationPending)
            #expect(session.accessorySuppressionRequests == [true])
        }
    
        @Test
        @MainActor
        func findRelinquishingOwnershipStartsFreshAfterRepairBudgetIsExhausted() async {
            let paneId = UUID()
            let session = TerminalKeyboardInputSessionSpy()
            session.acquireResults = [false, false]
            let coordinator = makeTerminalKeyboardCoordinator()
            coordinator.terminalProvider = { requestedPaneId in
                requestedPaneId == paneId ? session : nil
            }
            coordinator.setActivePane(paneId)
            coordinator.setViewActive(true)
            coordinator.setPaneInputEligible(true, for: paneId)
            coordinator.setWindowAttached(true, for: paneId)
            await drainMainQueue()
            session.resetCommands()
    
            coordinator.directTouchOnTerminal()
            await drainMainQueue()
            await drainMainQueue()
            await drainMainQueue()
    
            #expect(session.acquireCount == 2)
            #expect(!session.snapshot.isSoftwareInputActive)
    
            // UIFindInteraction may resign the terminal before its visibility
            // callback reaches the coordinator. That leaves input already absent
            // when Find takes ownership, so the normal release branch cannot be
            // relied on to reset a stale presentation-repair budget.
            coordinator.setFindNavigatorActive(true, for: paneId)
            await drainMainQueue()
            session.resetCommands()
            session.acquireResults = [true]
    
            coordinator.setFindNavigatorActive(false, for: paneId)
            await drainMainQueue()
    
            #expect(session.acquireCount == 1)
            #expect(session.snapshot.isSoftwareInputActive)
        }
    }
}
#endif
