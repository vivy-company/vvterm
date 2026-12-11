#if os(iOS)
import SwiftUI
import XCTest
@testable import VVTerm

@MainActor
final class EnvironmentFilterMenuTests: XCTestCase {
    func testFilterKeepsItsTouchTargetAtAccessibilityTextSizes() {
        for size in [DynamicTypeSize.large, .accessibility3] {
            let menu = EnvironmentFilterMenu(
                selected: .constant(nil), environments: [], serverCounts: [:],
                onCreateCustom: {}, onEditCustom: { _ in }, onDeleteCustom: { _ in }
            )
            .buttonStyle(.plain)
            .environment(\.dynamicTypeSize, size)
            .fixedSize()

            let host = UIHostingController(rootView: menu)
            let target = host.sizeThatFits(in: CGSize(width: 300, height: 200))
            XCTAssertGreaterThanOrEqual(target.width, 44)
            XCTAssertGreaterThanOrEqual(target.height, 44)
        }
    }
}
#endif
