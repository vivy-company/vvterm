import SwiftUI
#if os(macOS)
import AppKit
#endif
import Testing
@testable import VVTerm

@MainActor
struct RemoteFileBrowserScreenTests {
    @Test
    func uploadSelectionStartsTransferAfterPickerDismissal() throws {
        let suiteName = "RemoteFileBrowserScreenTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let browser = RemoteFileBrowserStore(defaults: defaults)
        let server = Server(
            workspaceId: UUID(),
            name: "Upload test",
            host: "example.com",
            username: "test"
        )
        let tab = RemoteFileTab(serverId: server.id)
        let screen = RemoteFileBrowserScreen(
            browser: browser,
            server: server,
            fileTab: tab,
            connectionActions: { EmptyView() }
        )
        let coordinator = browser.operationCoordinator(for: tab, server: server)
        defer { coordinator.cancelAll() }

        // UIKit can return the selection after SwiftUI has cleared the sheet state.
        #expect(screen.presentation == nil)
        screen.handleUploadSelection(
            .success([URL(fileURLWithPath: "/selected.txt")]),
            toPresentedDestination: "/destination"
        )

        let operation = try #require(coordinator.operations.first)
        #expect(coordinator.operations.count == 1)
        #expect(operation.kind == .upload)
        guard case .running = operation.phase else {
            Issue.record("The selected file must start an upload.")
            return
        }
    }

    #if os(macOS)
    @Test
    func toolbarUploadCommandConsumesCommandAndPresentsOpenPanel() async throws {
        let suiteName = "RemoteFileBrowserScreenTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let browser = RemoteFileBrowserStore(defaults: defaults)
        let server = Server(
            workspaceId: UUID(),
            name: "Upload test",
            host: "example.com",
            username: "test"
        )
        let tab = RemoteFileTab(serverId: server.id)
        let appLockManager = AppLockManager()
        let screen = RemoteFileBrowserScreen(
            browser: browser,
            server: server,
            fileTab: tab,
            connectionActions: { EmptyView() }
        )
        .environmentObject(appLockManager)

        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 800, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = NSHostingView(rootView: screen)
        window.makeKeyAndOrderFront(nil)
        defer {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet, returnCode: .cancel)
            }
            window.orderOut(nil)
        }

        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        let other = NSWindow(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: false)
        other.makeKeyAndOrderFront(nil)
        defer { other.orderOut(nil) }
        browser.requestUploadPicker(for: tab, destinationPath: "/")

        var panelPresented = false
        for _ in 0..<25 {
            if let sheet = window.attachedSheet as? NSOpenPanel {
                panelPresented = true
                window.endSheet(sheet, returnCode: .cancel)
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(browser.pendingToolbarCommand == nil)
        #expect(panelPresented)
        let original = browser.operationCoordinator(for: tab, server: server)
        browser.disconnect(serverId: server.id)
        #expect(!browser.owns(original, for: tab.id))
        let replacement = browser.operationCoordinator(for: tab, server: server)
        #expect(browser.owns(replacement, for: tab.id))
        #expect(!browser.owns(original, for: tab.id))
    }
    #endif
}
