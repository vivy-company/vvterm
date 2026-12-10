extension StoreManagerEffects {
    static func live(engagementTracker: EngagementTracker) -> Self {
        Self(
            notePaywallPresented: engagementTracker.notePaywallPresented,
            requestReviewAfterPurchase: engagementTracker.requestReviewAfterPurchase
        )
    }
}
