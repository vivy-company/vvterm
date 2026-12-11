#if os(macOS)
import SwiftUI
import Testing
@testable import VVTerm

@MainActor
struct ServerGroupDisclosureLayoutTests {
    @Test(arguments: [CGFloat(0), 0.25, 0.5, 0.75, 1])
    func groupHeightFollowsDisclosureProgress(_ progress: CGFloat) {
        let group = ServerGroupDisclosureLayout(progress: progress) {
            VStack(spacing: 2) {
                Color.red.frame(height: 32)
                Color.blue.frame(height: 46)
            }
            .frame(width: 200)
        }
        let host = NSHostingView(rootView: group)
        #expect(host.fittingSize == CGSize(width: 200, height: 80 * progress))
    }
}
#endif
