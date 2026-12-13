#if os(iOS)
import Combine
import SwiftUI
import UIKit
import XCTest
@testable import VVTerm

@available(iOS 18.0, *)
struct ActiveAppearanceProbeView: View {
    @Environment(\.appearsActive) private var appearsActive
    let onUpdate: (Bool, UIView?) -> Void

    var body: some View {
        ViewProbeRepresentable(appearsActive: appearsActive, onUpdate: onUpdate)
    }
}

private struct ViewProbeRepresentable: UIViewRepresentable {
    let appearsActive: Bool
    let onUpdate: (Bool, UIView?) -> Void

    func makeUIView(context: Context) -> UIView { UIView() }

    func updateUIView(_ uiView: UIView, context: Context) {
        onUpdate(appearsActive, uiView)
    }
}

struct NavigationDetailLabel: UIViewRepresentable {
    static let tag = 9153
    let text: String
    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.tag = Self.tag
        return label
    }
    func updateUIView(_ label: UILabel, context: Context) { label.text = text }
}

final class RecordingSplitViewController: UISplitViewController {
    private let simulatedCollapse: Bool
    private(set) var shownColumns: [UISplitViewController.Column] = []
    private(set) var hiddenColumns: [UISplitViewController.Column] = []
    var simulatedDisplayMode: UISplitViewController.DisplayMode = .oneBesideSecondary

    init(collapsed: Bool) {
        self.simulatedCollapse = collapsed
        super.init(style: .doubleColumn)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isCollapsed: Bool { simulatedCollapse }
    override var displayMode: UISplitViewController.DisplayMode { simulatedDisplayMode }

    override func hide(_ column: UISplitViewController.Column) {
        hiddenColumns.append(column)
    }

    override func show(_ column: UISplitViewController.Column) {
        shownColumns.append(column)
    }
}
#endif
