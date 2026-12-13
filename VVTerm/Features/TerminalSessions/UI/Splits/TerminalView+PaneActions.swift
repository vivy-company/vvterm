import Foundation
import SwiftUI
import os.log
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension TerminalTabView {
    func handlePaneExit(paneId: UUID) {
        let startToken = tabManager.transportCoordinator.connectionOwnershipToken(for: paneId)
        tabManager.updatePaneState(paneId, connectionState: .disconnected)
        guard let startToken else { return }
        Task {
            await tabManager.transportCoordinator.unregisterSSHClient(
                for: paneId,
                ifOwnedBy: startToken
            )
        }
    }

    // MARK: - Split Actions

    private func splitPane(_ paneId: UUID, placement: TerminalSplitPlacement) {
        guard storeManager.allowsProFeatures else {
            showingSplitPaneUpgradeAlert = true
            return
        }
        focusPane(paneId)
        let newPaneId: UUID?
        switch placement {
        case .right:
            newPaneId = tabManager.splitRight(
                tab: tab,
                paneId: paneId,
                hasProAccess: storeManager.allowsProFeatures
            )
        case .left:
            newPaneId = tabManager.splitLeft(
                tab: tab,
                paneId: paneId,
                hasProAccess: storeManager.allowsProFeatures
            )
        case .down:
            newPaneId = tabManager.splitDown(
                tab: tab,
                paneId: paneId,
                hasProAccess: storeManager.allowsProFeatures
            )
        case .up:
            newPaneId = tabManager.splitUp(
                tab: tab,
                paneId: paneId,
                hasProAccess: storeManager.allowsProFeatures
            )
        }
        guard newPaneId != nil else { return }
        #if os(iOS)
        layoutVersion += 1
        #endif
    }

    func terminalContextMenuActions(for paneId: UUID) -> TerminalContextMenuActions {
        TerminalContextMenuActions(
            focus: { focusPane(paneId) },
            splitRight: { splitPane(paneId, placement: .right) },
            splitLeft: { splitPane(paneId, placement: .left) },
            splitDown: { splitPane(paneId, placement: .down) },
            splitUp: { splitPane(paneId, placement: .up) },
            currentTitle: {
                tabManager.titleStore.displayTitle(forPane: paneId, fallback: tab.title) ?? tab.title
            },
            setTitle: { title in
                tabManager.setPaneTitleOverride(title, for: paneId)
            }
        )
    }

    func closeCurrentPane() {
        #if os(macOS)
        if let onAnimatedClose = macPaneChromeActions?.onAnimatedClosePane {
            onAnimatedClose(tab, tab.focusedPaneId)
            return
        }
        #endif
        tabManager.closePane(tab: tab, paneId: tab.focusedPaneId)
    }

    func handleSplitCommand(_ command: TerminalSplitCommand) {
        switch tabManager.performSplitCommand(
            command,
            in: tab,
            hasProAccess: storeManager.allowsProFeatures
        ) {
        case .performed:
            #if os(iOS)
            if command.createsPane {
                layoutVersion += 1
            }
            #endif
        case .requiresUpgrade:
            showingSplitPaneUpgradeAlert = true
        case .requiresCloseConfirmation:
            requestClosePane()
        case .unavailable:
            break
        }
    }

    // MARK: - Voice Input

    private var voiceOverlay: some View {
        VoiceRecordingView(
            audioService: audioService,
            onStop: { finishVoiceRecording() },
            onCancel: {
                cancelVoiceRecording()
            },
            isProcessing: voiceProcessing
        )
    }

    var shouldShowVoiceOverlay: Bool {
        guard isSelected, hasFocusedTerminal, showingVoiceRecording, voiceDraftTarget == nil else { return false }
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom != .phone
                || tabManager.presentationState.voicePresentation(for: tab.focusedPaneId).showsRecordingPanel
        else { return false }
        return tabManager.sessionState
            .paneState(for: tab.focusedPaneId)?.connectionState.isConnected == true
        #else
        return true
        #endif
    }

    var platformVoiceOverlay: some View {
        #if os(iOS)
        voiceOverlay
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.horizontal, 16)
            .padding(.bottom, 0)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .zIndex(1)
        #else
        voiceOverlay
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        #endif
    }

    #if os(macOS)
    func updateKeyMonitor() {
        if isSelected {
            setupKeyMonitor()
        } else {
            cleanupKeyMonitor()
        }
    }

    private func setupKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [self] event in
            handleMonitoredKeyDown(event)
        }
    }

    func cleanupKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func handleMonitoredKeyDown(_ event: NSEvent) -> NSEvent? {
        handleVoiceShortcut(event)
    }

    private func handleVoiceShortcut(_ event: NSEvent) -> NSEvent? {
        guard isSelected else { return event }

        let keyCodeEscape: UInt16 = 53
        let keyCodeReturn: UInt16 = 36

        if showingVoiceRecording {
            if event.keyCode == keyCodeEscape {
                cancelVoiceRecording()
                return nil
            }
            if event.keyCode == keyCodeReturn {
                toggleVoiceRecording()
                return nil
            }
        }

        guard MacTerminalShortcut.toggleVoiceRecording.matches(event) else {
            return event
        }
        toggleVoiceRecording()
        return nil
    }
    #else
    func updateKeyMonitor() {}
    func cleanupKeyMonitor() {}
    #endif

    func toggleVoiceRecording(style: TerminalVoicePresentationState.RecordingStyle = .panel) {
        if showingVoiceRecording {
            finishVoiceRecording()
        } else {
            startVoiceRecording(style: style)
        }
    }

    private func startVoiceRecording(style: TerminalVoicePresentationState.RecordingStyle) {
        let composer = tabManager.richPasteRuntimeStore.runtime(for: tab.focusedPaneId, tabManager: tabManager).composer
        voiceDraftTarget = composer.mode == .chat ? composer : nil
        #if os(iOS)
        tabManager.presentationState.applyVoiceEvent(.recordingStarted(style), for: tab.focusedPaneId)
        #endif
        audioService.cancelRecording()
        #if os(iOS)
        let terminal = focusedTerminal
        let lifecycleState: @MainActor @Sendable () -> AudioCaptureLifecycleState = { [weak terminal] in
            AudioCaptureLifecycleState(
                applicationIsActive: UIApplication.shared.applicationState == .active,
                sceneIsActive: terminal?.window?.windowScene?.activationState == .foregroundActive
            )
        }
        #else
        let lifecycleState: @MainActor @Sendable () -> AudioCaptureLifecycleState = {
            AudioCaptureLifecycleState(
                applicationIsActive: NSApplication.shared.isActive,
                sceneIsActive: NSApplication.shared.isActive
            )
        }
        #endif
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            startVoiceRecordingOperation(lifecycleState: lifecycleState)
        }
    }

    private func startVoiceRecordingOperation(
        lifecycleState: @escaping @MainActor @Sendable () -> AudioCaptureLifecycleState
    ) {
        voiceRecordingOperation.startRecording(
            operation: { [audioService] operationID in
                try await audioService.startRecording(
                    operationID: operationID,
                    lifecycleState: lifecycleState
                )
            },
            onStarted: {},
            onFailure: { error in
                voiceDraftTarget = nil
                publishVoiceRecordingState(false)
                if let recordingError = error as? AudioService.RecordingError {
                    permissionErrorMessage = recordingError.localizedDescription
                } else {
                    permissionErrorMessage = error.localizedDescription
                }
                showingPermissionError = true
            }
        )
    }

    func cancelVoiceRecording() {
        voiceDraftTarget = nil
        voiceRecordingOperation.cancel()
        audioService.cancelRecording()
        publishVoiceRecordingState(false)
    }

    private func finishVoiceRecording() {
        guard !voiceProcessing else { return }
        let draftTarget = voiceDraftTarget
        voiceRecordingOperation.startProcessing(
            operation: { [audioService] operationID in
                await audioService.stopRecording(operationID: operationID)
            },
            onSuccess: { text in
                let fallback = text.isEmpty ? audioService.partialTranscription : text
                if let draftTarget {
                    draftTarget.appendTranscription(fallback)
                } else {
                    sendTranscriptionToTerminal(fallback)
                }
                voiceDraftTarget = nil
                publishVoiceRecordingState(false)
            },
            onFailure: { error in
                voiceDraftTarget = nil
                publishVoiceRecordingState(false)
                permissionErrorMessage = error.localizedDescription
                showingPermissionError = true
            }
        )
    }

    private func sendTranscriptionToTerminal(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let terminal = focusedTerminal else { return }
        let paneId = tab.focusedPaneId
        #if os(iOS)
        let shouldShowReturnControl = tabManager.keyboardCoordinator.isUserHidden
        #endif
        terminal.sendText(trimmed)
        #if os(iOS)
        if shouldShowReturnControl {
            tabManager.presentationState.applyVoiceEvent(.transcriptionSent, for: paneId)
        }
        #endif
    }

    func publishVoiceRecordingState(_ isRecording: Bool) {
        #if os(iOS)
        for paneId in tab.allPaneIds where !isRecording || paneId != tab.focusedPaneId {
            tabManager.presentationState.applyVoiceEvent(.recordingStopped, for: paneId)
        }
        #endif
    }
}
