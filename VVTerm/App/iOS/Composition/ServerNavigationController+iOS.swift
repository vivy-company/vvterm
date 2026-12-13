#if os(iOS)
import UIKit

/// The sidebar owns the native bar. Detail content owns its SwiftUI toolbar.
final class ServerNavigationController: UINavigationController, UINavigationControllerDelegate {
    private let column: UISplitViewController.Column

    init(rootViewController: UIViewController, column: UISplitViewController.Column) {
        self.column = column
        super.init(rootViewController: rootViewController)
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateBars()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        updateBars()
    }

    func navigationController(_ navigationController: UINavigationController,
                              willShow viewController: UIViewController, animated: Bool) {
        updateBars(for: viewController, animated: animated)
    }

    private func updateBars() {
        updateBars(for: topViewController, animated: false)
    }

    private func updateBars(for viewController: UIViewController?, animated: Bool) {
        let hidden = column != .primary || viewController !== viewControllers.first
        if isNavigationBarHidden != hidden {
            setNavigationBarHidden(hidden, animated: animated)
        }
        #if compiler(>=6.4)
        if #available(iOS 27.1, *), column == .primary {
            let hasToolbarItems = viewController?.toolbarItems?.isEmpty == false
            let hideToolbar = hidden || !hasToolbarItems || traitCollection.verticalBarEdge == .unspecified
            if isToolbarHidden != hideToolbar {
                setToolbarHidden(hideToolbar, animated: false)
            }
        }
        #endif
    }
}
#endif
