#if os(macOS)
import SwiftUI
import Testing
@testable import VVTerm

@MainActor
struct ServerGroupDragPreviewTests {
    @Test(arguments: [ColorScheme.light, .dark])
    func groupTitlesRenderOnATransparentBackground(_ scheme: ColorScheme) throws {
        let server = Server(workspaceId: UUID(), name: "Preview Server", host: "example.invalid", username: "user")
        let entry = SessionListEntry(
            id: .terminal(serverID: server.id, tabID: UUID()),
            title: "Terminal tab",
            createdAt: .now,
            panes: [],
            fileStatus: nil,
            path: nil
        )
        let group = VStack(alignment: .leading, spacing: 0) {
            ServerGroupHeading(
                server: server,
                expanded: .constant(true),
                showsTabButtons: false,
                hasStatsTab: false,
                onOpenStats: {},
                onNewFiles: {},
                onNewTerminal: {},
                options: { EmptyView() }
            )
            SidebarSessionRow(
                entry: entry,
                serverName: server.name,
                selected: false,
                isDragging: false,
                close: {}
            ) {
                Button("Terminal tab") {}
                    .buttonStyle(.plain)
            }
            .frame(height: 32)
        }
        .frame(width: 230)
        .environment(\.colorScheme, scheme)
        // The detached preview must supply its own ink for both titles.
        .foregroundStyle(Color.clear)

        let renderer = ImageRenderer(content: group)
        renderer.scale = 1
        let pixels = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        // Sample only the title columns, clear of icons and trailing controls.
        func containsText(in rows: Range<Int>) -> Bool {
            rows.contains { y in
                (26..<90).contains { x in (pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 }
            }
        }
        #expect(containsText(in: 0..<28))
        #expect(containsText(in: 28..<pixels.pixelsHigh))
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func draggedSessionRowRendersCapsuleAndInk(_ scheme: ColorScheme) throws {
        let entry = SessionListEntry(
            id: .terminal(serverID: UUID(), tabID: UUID()),
            title: "Long Terminal Title For Drag",
            createdAt: .now,
            panes: [],
            fileStatus: nil,
            path: nil
        )
        let row = SidebarSessionRow(
            entry: entry,
            serverName: "Server",
            selected: false,
            isDragging: true,
            close: {}
        ) {
            SessionListRow(entry: entry, isSelected: false)
                .padding(.leading, 8)
                .frame(height: SessionTabLiveReorderPolicy.rowHeight)
        }
        .frame(width: 220, height: SessionTabLiveReorderPolicy.rowHeight)
        .environment(\.colorScheme, scheme)
        .foregroundStyle(Color.clear)

        let renderer = ImageRenderer(content: row)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        #expect(image.width == 220)
        #expect(image.height == 32)
        let pixels = NSBitmapImageRep(cgImage: image)
        let hasTextInk = (0..<pixels.pixelsHigh).contains { y in
            (40..<140).contains { x in (pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 }
        }
        #expect(hasTextInk)
    }

    @Test
    func hoverUsesActualTabFramesIncludingActivityMonitor() {
        let server = UUID()
        let terminal = SessionDestination.terminal(serverID: server, tabID: UUID())
        let files = SessionDestination.files(serverID: server, tabID: UUID())
        let stats = SessionDestination.stats(serverID: server, tabID: UUID())
        let frames = [
            terminal: CGRect(x: 12, y: 30, width: 264, height: 32),
            files: CGRect(x: 12, y: 64, width: 264, height: 34),
            stats: CGRect(x: 12, y: 100, width: 264, height: 32)
        ]
        func hit(_ x: CGFloat, _ y: CGFloat) -> SessionDestination? {
            SidebarTabHover.destination(at: CGPoint(x: x, y: y), in: frames)
        }
        #expect(hit(22, 31) == terminal)
        #expect(hit(150, 97) == files)
        #expect(hit(150, 99) == nil)
        #expect(hit(22, 100) == stats)
        #expect(hit(150, 116) == stats)
        #expect(hit(264, 131.5) == stats)
        #expect(hit(150, 132) == nil)
        #expect(hit(4, 116) == nil)
        #expect(hit(.nan, 116) == nil)
    }

    @Test
    func liveReorderPolicySwapsAtHalfStrideWithContinuousVisualPosition() {
        let stride = SessionTabLiveReorderPolicy.rowStride
        let grabOffset: CGFloat = 16

        // Before crossing midpoint into slot 1: stays in slot 0.
        let beforeSwap = SessionTabLiveReorderPolicy.resolve(
            pointerY: 16 + 15,
            grabOffsetInRow: grabOffset,
            currentIndex: 0,
            count: 3
        )
        #expect(beforeSwap.targetIndex == 0)
        #expect(beforeSwap.visualOffsetY == 15)

        // Crossing midpoint into slot 1: swaps to slot 1 while keeping visual Y continuous.
        let afterSwap = SessionTabLiveReorderPolicy.resolve(
            pointerY: 16 + 18,
            grabOffsetInRow: grabOffset,
            currentIndex: 0,
            count: 3
        )
        #expect(afterSwap.targetIndex == 1)
        #expect(CGFloat(afterSwap.targetIndex) * stride + afterSwap.visualOffsetY == 18)

        // Dragging past end clamps to final slot.
        let pastEnd = SessionTabLiveReorderPolicy.resolve(
            pointerY: 500,
            grabOffsetInRow: grabOffset,
            currentIndex: 1,
            count: 3
        )
        #expect(pastEnd.targetIndex == 2)
    }

    @Test
    func serverGroupLiveReorderHandlesVariableHeightsWithoutPingPong() {
        // Tall section (170pt) above short section (36pt), spacing 4pt.
        let heights: [CGFloat] = [170, 36]
        let grabOffset: CGFloat = 14

        // Drag tall section down so its bottom (23 + 170 = 193) crosses short midpoint (174 + 18 = 192).
        let swapDown = ServerGroupLiveReorderPolicy.resolve(
            pointerY: 23 + grabOffset,
            grabOffsetInSection: grabOffset,
            currentIndex: 0,
            heights: heights
        )
        #expect(swapDown.targetIndex == 1)
        // Post-swap origin of index 1 is 36 + 4 = 40; visual position remains 40 + (-17) = 23.
        #expect(40 + swapDown.visualOffsetY == 23)

        // Immediately evaluating the same pointer position after swap must NOT bounce back up.
        let postSwapHeights: [CGFloat] = [36, 170]
        let steady = ServerGroupLiveReorderPolicy.resolve(
            pointerY: 23 + grabOffset,
            grabOffsetInSection: grabOffset,
            currentIndex: 1,
            heights: postSwapHeights
        )
        #expect(steady.targetIndex == 1)
        #expect(40 + steady.visualOffsetY == 23)

        // Dragging up past short section's midpoint (18) swaps cleanly back to index 0.
        let swapUp = ServerGroupLiveReorderPolicy.resolve(
            pointerY: 16 + grabOffset,
            grabOffsetInSection: grabOffset,
            currentIndex: 1,
            heights: postSwapHeights
        )
        #expect(swapUp.targetIndex == 0)
        #expect(swapUp.visualOffsetY == 16)
    }
}
#endif
