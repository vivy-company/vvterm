#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import VVTerm

@MainActor
final class RemoteFileBrowserLayoutTests: XCTestCase {
    func testInlineEditorInsetsStayInsideSmallAndUnlaidOutRows() {
        let cell = MacOSRemoteFileTableView.InlineEditingTextFieldCell(textCell: "")
        XCTAssertEqual(cell.drawingRect(forBounds: .zero), .zero)
        XCTAssertEqual(
            cell.drawingRect(forBounds: NSRect(x: 0, y: 0, width: 10, height: 24)),
            NSRect(x: 5, y: 3, width: 0, height: 18)
        )
        XCTAssertEqual(
            cell.drawingRect(forBounds: NSRect(x: 0, y: 0, width: 100, height: 24)),
            NSRect(x: 8, y: 3, width: 84, height: 18)
        )
    }

    func testNativeSurfacesFollowAppearance() {
        let screen = makeScreen()
        XCTAssertEqual(screen.chromeSurfaceColor, Color(nsColor: .windowBackgroundColor))
        XCTAssertEqual(screen.raisedSurfaceColor, Color(nsColor: .controlBackgroundColor))
    }

    func testTableRespectsToolbarOnFirstLayoutAndAfterUpdates() async throws {
        let screen = makeScreen()
        let host = NSHostingView(rootView: screen.browserContent(screen.snapshot))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.toolbar = NSToolbar(identifier: "RemoteFileBrowserLayoutTests")
        window.toolbarStyle = .unified
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(descendant(of: NSTableView.self, in: host))
        XCTAssertFalse(table.usesAlternatingRowBackgroundColors, "Empty table space must not draw file-like stripes")
        let scroll = try XCTUnwrap(table.enclosingScrollView)
        let initialFrame = scroll.convert(scroll.bounds, to: nil)
        XCTAssertLessThanOrEqual(initialFrame.maxY, window.contentLayoutRect.maxY + 1)
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        let updatedFrame = scroll.convert(scroll.bounds, to: nil)
        XCTAssertEqual(initialFrame.maxY, updatedFrame.maxY, accuracy: 1)
        XCTAssertEqual(initialFrame.height, updatedFrame.height, accuracy: 1)
    }

    func testOpeningAndClosingDetailsKeepsScrolledFolderUnderPointer() async throws {
        let screen = makeScreen()
        screen.browser.updateState(for: screen.fileTab) { state in
            state.directoryPhase = .loaded
            state.entries = (0..<100).map { index in
                RemoteFileEntry(
                    name: "Folder \(index)", path: "/Folder \(index)", type: .directory,
                    size: nil, modifiedAt: nil, permissions: nil, symlinkTarget: nil
                )
            }
        }
        let host = NSHostingView(rootView: screen.environmentObject(AppLockManager()))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 500),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(descendant(of: NSTableView.self, in: host))
        let row = 75
        table.scrollRowToVisible(row + 3)
        let pointer = table.convert(NSPoint(x: 60, y: table.rect(ofRow: row).midY), to: nil)
        let initialWidth = try XCTUnwrap(table.enclosingScrollView).frame.width
        XCTAssertGreaterThan(table.visibleRect.minY, 0)
        XCTAssertTrue(table.visibleRect.contains(table.convert(pointer, from: nil)))

        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        XCTAssertEqual(screen.snapshot.selectedEntry, screen.snapshot.entries[row])
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval / 2))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(try XCTUnwrap(table.enclosingScrollView).frame.width, initialWidth, accuracy: 1)
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
        host.layoutSubtreeIfNeeded()
        let selected = try XCTUnwrap(descendant(of: NSTableView.self, in: host))
        XCTAssertLessThan(try XCTUnwrap(selected.enclosingScrollView).frame.width, initialWidth)
        XCTAssertTrue(selected === table)
        XCTAssertEqual(selected.row(at: selected.convert(pointer, from: nil)), row)

        selected.deselectAll(nil)
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        let cleared = try XCTUnwrap(descendant(of: NSTableView.self, in: host))
        XCTAssertEqual(try XCTUnwrap(cleared.enclosingScrollView).frame.width, initialWidth, accuracy: 1)
        XCTAssertTrue(cleared === table)
        XCTAssertEqual(cleared.row(at: cleared.convert(pointer, from: nil)), row)

        screen.browser.updateState(for: screen.fileTab) { $0.currentPath = "/Folder 75" }
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        let opened = try XCTUnwrap(descendant(of: NSTableView.self, in: host))
        XCTAssertTrue(opened.visibleRect.intersects(opened.rect(ofRow: 0)))
    }

    private func makeScreen() -> RemoteFileBrowserScreen<EmptyView> {
        let server = Server(workspaceId: UUID(), name: "Test", host: "example.invalid", username: "test")
        let defaults = UserDefaults(suiteName: "RemoteFileBrowserLayoutTests.\(UUID().uuidString)")!
        return RemoteFileBrowserScreen(
            browser: RemoteFileBrowserStore(defaults: defaults),
            server: server,
            fileTab: RemoteFileTab(serverId: server.id, seedPath: "/"),
            connectionActions: { EmptyView() }
        )
    }

    private func descendant<T: NSView>(of type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        return view.subviews.lazy.compactMap { self.descendant(of: type, in: $0) }.first
    }
}
#endif
