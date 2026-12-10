@MainActor
struct StoreManagerEffects {
    let notePaywallPresented: () -> Void
    let requestReviewAfterPurchase: () -> Void

    static let none = Self(notePaywallPresented: {}, requestReviewAfterPurchase: {})
}
