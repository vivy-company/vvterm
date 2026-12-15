//
//  TerminalView.swift
//  VVTerm
//
//  Renders a single tab's terminal content (with optional splits).
//  Each tab is isolated - splits happen within the tab, not across tabs.
//

import Foundation
import SwiftUI
import os.log
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

// MARK: - Terminal Tab View

/// Renders a single terminal tab with its split layout
struct TerminalTabView: View {
    let tab: TerminalTab
    let server: Server
    let tabManager: TerminalTabManager
    let securityActions: TerminalSecurityActions
    let isSelected: Bool
    let isSplitZoomed: Bool
    let appearance: TerminalAppearanceSnapshot
    @ObservedObject var voiceSettingsStore: VoiceSettingsStore
    @ObservedObject var audioService: AudioService
    @ObservedObject var voiceRecordingOperation: VoiceRecordingOperationCoordinator
    #if os(macOS)
    @ObservedObject var macPaneCloseAnimator: MacTerminalPaneCloseAnimator
    var macPaneChromeActions: MacTerminalPaneChromeActions? = nil
    #endif

    @State var layoutVersion: Int = 0
    @State private var showingCloseConfirmation = false
    @State var showingSplitPaneUpgradeAlert = false

    @EnvironmentObject var ghosttyApp: GhosttyRuntime
    @EnvironmentObject var storeManager: StoreManager
    @Environment(\.scenePhase) var scenePhase

    @State var voiceDraftTarget: TerminalComposerStore?
    @State var showingPermissionError = false
    @State var permissionErrorMessage = ""
    #if os(macOS)
    @State var keyMonitor: Any?
    #endif

    private var dividerColor: Color {
        guard let components = ThemeColorParser.splitDividerComponents(
            for: appearance.activeTheme.palette.backgroundHex
        ) else {
            return Color(white: 0.3)
        }
        return Color(
            .sRGB,
            red: components.red,
            green: components.green,
            blue: components.blue,
            opacity: components.alpha
        )
    }

    var focusedTerminal: GhosttyTerminalView? {
        tabManager.terminalSurfaceStore.ghosttySurface(for: tab.focusedPaneId)
    }

    var hasFocusedTerminal: Bool {
        focusedTerminal != nil
    }

    var showingVoiceRecording: Bool { voiceRecordingOperation.isActive }
    var voiceProcessing: Bool { voiceRecordingOperation.isProcessing }

    /// Split actions for menu commands - only active when this tab is selected
    private var splitActions: TerminalSplitActions? {
        guard isSelected else { return nil }
        return TerminalSplitActions(
            perform: handleSplitCommand,
            isEnabled: { tabManager.canPerformSplitCommand($0, in: tab) },
            isZoomed: { isSplitZoomed }
        )
    }

    @ViewBuilder
    private func withTerminalKeyboardAvoidance<Content: View>(_ content: Content) -> some View {
        #if os(iOS)
        // The iOS tab container owns the stationary keyboard viewport.
        content
        #else
        content.terminalKeyboardAvoidance(
            focusedPaneId: isSelected ? tab.focusedPaneId : nil,
            paneIds: tab.allPaneIds,
            terminalSurfaceChange: tabManager.terminalSurfaceStore.latestChange,
            terminalProvider: { tabManager.terminalSurfaceStore.ghosttySurface(for: $0) }
        )
        #endif
    }

    var body: some View {
        withTerminalKeyboardAvoidance(ZStack {
            // Refresh when terminals register/unregister so overlays can update immediately.
            let _ = tabManager.terminalSurfaceStore.latestChange
            #if os(macOS)
            MacTerminalSplitTileCanvas(
                layout: tab.layout,
                rootPaneId: tab.rootPaneId,
                focusedPaneId: tab.focusedPaneId,
                isSplitZoomed: isSplitZoomed,
                closingPaneId: macPaneCloseAnimator.closingPaneId(for: tab.id),
                onCloseFinished: { macPaneCloseAnimator.animationFinished(for: tab.id, paneId: $0) },
                dividerColor: dividerColor,
                onFocusPane: { focusPane($0) },
                onUpdateRatio: { node, ratio in
                    updateRatio(node: node, newRatio: ratio)
                },
                onEqualize: { equalizeLayout() }
            ) { paneId, position in
                macPaneView(paneId: paneId, position: position)
            }
            #else
            if isSplitZoomed, tab.hasSplits {
                renderPane(tab.focusedPaneId, hasSplits: false, isTopLeft: true, isTopEdge: true)
            } else if let layout = tab.layout {
                renderNode(layout, isTopLeft: true, isTopEdge: true)
            } else {
                renderPane(tab.rootPaneId, hasSplits: false, isTopLeft: true, isTopEdge: true)
            }
            #endif

            if shouldShowVoiceOverlay {
                platformVoiceOverlay
            }
        }
        .terminalCommandFocusValues(
            activeServerId: isSelected ? server.id : nil,
            activePaneId: isSelected ? tab.focusedPaneId : nil,
            splitActions: splitActions
        )
        )
        .terminalCloseConfirmationAlert(
            isPresented: $showingCloseConfirmation,
            message: String(localized: "The remote connection will be terminated."),
            onClose: closeCurrentPane
        )
        .alert("Voice Input Unavailable", isPresented: $showingPermissionError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(permissionErrorMessage)
        }
        .splitPaneProFeatureAlert(isPresented: $showingSplitPaneUpgradeAlert)
        .onAppear {
            updateKeyMonitor()
        }
        .onChange(of: voiceSettingsStore.settings.terminalVoiceButtonEnabled) { enabled in
            if !enabled { cancelVoiceRecording() }
        }
        .onChange(of: isSelected) { _ in
            updateKeyMonitor()
            if isSelected {
                focusPane(tab.focusedPaneId)
            } else {
                cancelVoiceRecording()
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                cancelVoiceRecording()
            }
        }
        .onChange(of: showingVoiceRecording) { isRecording in
            publishVoiceRecordingState(isRecording)
        }
        .onChange(of: tab.focusedPaneId) { _ in
            if voiceDraftTarget != nil { cancelVoiceRecording() }
            if showingVoiceRecording {
                publishVoiceRecordingState(true)
            }
        }
        .onDisappear {
            cleanupKeyMonitor()
            cancelVoiceRecording()
            publishVoiceRecordingState(false)
        }
    }

    func requestClosePane() {
        #if os(iOS)
        tabManager.keyboardCoordinator.deactivateInputImmediately(reason: .routeModal)
        #endif
        showingCloseConfirmation = true
    }

    #if os(macOS)
    private func macPaneView(
        paneId: UUID,
        position: MacTerminalPaneChromePosition
    ) -> some View {
        TerminalPaneView(
            paneId: paneId,
            server: server,
            tabManager: tabManager,
            securityActions: securityActions,
            isFocused: tab.focusedPaneId == paneId,
            isTabSelected: isSelected,
            onFocus: { focusPane(paneId) },
            onProcessExit: { handlePaneExit(paneId: paneId) },
            terminalContextMenuActions: terminalContextMenuActions(for: paneId),
            onPaneKeyboardShortcut: handleSplitCommand,
            appearance: appearance,
            showsVoiceButton: TerminalVoiceButtonVisibilityPolicy.isVisible(
                settingEnabled: voiceSettingsStore.settings.terminalVoiceButtonEnabled,
                tabSelected: isSelected,
                paneFocused: tab.focusedPaneId == paneId,
                recording: showingVoiceRecording
            ),
            onVoiceTrigger: { toggleVoiceRecording(style: $0) },
            composerVoice: voiceSettingsStore.settings.terminalVoiceButtonEnabled ? TerminalComposerVoiceInput(
                phase: tab.focusedPaneId == paneId ? voiceRecordingOperation.phase : .idle,
                audioLevel: audioService.audioLevel,
                duration: audioService.recordingDuration,
                toggle: { toggleVoiceRecording(style: .panel) },
                cancel: cancelVoiceRecording
            ) : nil,
            macChromePosition: position,
            macFallbackTitle: tab.title,
            macIsSplitZoomed: isSplitZoomed,
            macCanSplitRight: tabManager.canPerformSplitCommand(.splitRight, in: tab),
            macCanSplitDown: tabManager.canPerformSplitCommand(.splitDown, in: tab),
            macCanToggleZoom: tabManager.canPerformSplitCommand(.toggleZoom, in: tab),
            macCanClosePane: tabManager.canPerformSplitCommand(.closeFocusedPane, in: tab),
            macChromeActions: macPaneChromeActions
        )
    }
    #endif

    #if os(iOS)
    // MARK: - Render Split Tree

    private func renderNode(
        _ node: TerminalSplitNode,
        isTopLeft: Bool = true,
        isTopEdge: Bool = true
    ) -> AnyView {
        switch node {
        case .leaf(let paneId):
            return renderPane(
                paneId,
                hasSplits: tab.hasSplits,
                isTopLeft: isTopLeft,
                isTopEdge: isTopEdge
            )

        case .split(let split):
            let currentNode = node
            let ratioBinding = Binding<CGFloat>(
                get: { CGFloat(split.ratio) },
                set: { newRatio in
                    updateRatio(node: currentNode, newRatio: Double(newRatio))
                }
            )
            let firstTopLeft = isTopLeft
            let firstTopEdge = isTopEdge
            let secondTopLeft = false
            let secondTopEdge = split.direction == .horizontal ? isTopEdge : false

            return AnyView(
                SplitView(
                    split.direction == .horizontal ? .horizontal : .vertical,
                    ratioBinding,
                    dividerColor: dividerColor,
                    left: {
                        renderNode(
                            split.left,
                            isTopLeft: firstTopLeft,
                            isTopEdge: firstTopEdge
                        )
                    },
                    right: {
                        renderNode(
                            split.right,
                            isTopLeft: secondTopLeft,
                            isTopEdge: secondTopEdge
                        )
                    },
                    onEqualize: { equalizeLayout() }
                )
            )
        }
    }

    private func renderPane(
        _ paneId: UUID,
        hasSplits: Bool = false,
        isTopLeft: Bool = true,
        isTopEdge: Bool = true
    ) -> AnyView {
        return AnyView(
            TerminalPaneView(
                paneId: paneId,
                server: server,
                tabManager: tabManager,
                securityActions: securityActions,
                isFocused: tab.focusedPaneId == paneId,
                isTabSelected: isSelected,
                onFocus: { focusPane(paneId) },
                onProcessExit: { handlePaneExit(paneId: paneId) },
                terminalContextMenuActions: terminalContextMenuActions(for: paneId),
                onPaneKeyboardShortcut: handleSplitCommand,
                appearance: appearance,
                showsVoiceButton: TerminalVoiceButtonVisibilityPolicy.isVisible(
                    settingEnabled: voiceSettingsStore.settings.terminalVoiceButtonEnabled,
                    tabSelected: isSelected,
                    paneFocused: tab.focusedPaneId == paneId,
                    recording: showingVoiceRecording
                ),
                onVoiceTrigger: { toggleVoiceRecording(style: $0) },
                composerVoice: voiceSettingsStore.settings.terminalVoiceButtonEnabled ? TerminalComposerVoiceInput(
                    phase: tab.focusedPaneId == paneId ? voiceRecordingOperation.phase : .idle,
                    audioLevel: audioService.audioLevel,
                    duration: audioService.recordingDuration,
                    toggle: { toggleVoiceRecording(style: .panel) },
                    cancel: cancelVoiceRecording
                ) : nil
            )
            .id("\(paneId)-\(layoutVersion)")
        )
    }
    #endif

    // MARK: - Actions

    func focusPane(_ paneId: UUID) {
        tabManager.focusPane(in: tab, paneId: paneId)
    }

    private func updateRatio(node: TerminalSplitNode, newRatio: Double) {
        tabManager.updateSplitRatio(in: tab, node: node, ratio: newRatio)
    }

    private func equalizeLayout() {
        tabManager.equalizeSplitLayout(in: tab)
    }
}
