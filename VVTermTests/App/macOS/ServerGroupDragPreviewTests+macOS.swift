#if os(macOS)
import SwiftUI
import Testing
@testable import VVTerm

@MainActor
struct ServerGroupDragPreviewTests {
    @Test(arguments: [ColorScheme.light, .dark])
    func groupTitlesRenderOnATransparentBackground(_ scheme: ColorScheme) throws {
        let server = Server(workspaceId: UUID(), name: "Preview Server", host: "example.invalid", username: "user")
        let group = VStack(alignment: .leading, spacing: 0) {
            ServerGroupHeading(server: server, expanded: .constant(true), addTab: nil) { EmptyView() }
            SidebarSessionRow(selected: false, close: {}) {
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
}
#endif
