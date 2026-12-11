#if os(macOS)
import SwiftUI
import Testing
@testable import VVTerm

@MainActor
struct NoticeBannerLayoutTests {
    @Test func stackedBannerReservesHeightForTheFullMessageAndAction() {
        func height(message: String, withAction: Bool) -> CGFloat {
            let item = NoticeItem(
                id: "cloud-review", lane: .topBanner, level: .warning, leading: .icon("icloud.slash"),
                title: "Cloud data needs review", message: message,
                action: withAction ? NoticeAction(id: "review", title: "Review", handler: {}) : nil
            )
            return NSHostingView(rootView: NoticeBannerView(item: item, layout: .stacked).frame(width: 200)).fittingSize.height
        }

        let message = "Your local data is safe. Choose how to continue."
        let fullHeight = height(message: message, withAction: true)
        #expect(fullHeight > height(message: "Ready.", withAction: true))
        #expect(fullHeight > height(message: message, withAction: false))
    }
}
#endif
