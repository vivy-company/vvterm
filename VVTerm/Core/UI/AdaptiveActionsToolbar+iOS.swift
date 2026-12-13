#if os(iOS)
import SwiftUI

extension EnvironmentValues {
    var hasVerticalToolbar: Bool {
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) { return toolbarVerticalEdge != nil }
        #endif
        return false
    }
}

@available(iOS 27.1, *)
struct AdaptiveActionsToolbar<Actions: View>: ToolbarContent {
    @Environment(\.hasVerticalToolbar) private var hasVerticalToolbar
    @ViewBuilder let actions: () -> Actions

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: hasVerticalToolbar ? .bottomBar : .topBarTrailing) {
            actions()
        }
    }
}
#endif
