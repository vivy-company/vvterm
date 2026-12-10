import Foundation
import Testing
@testable import VVTerm

@MainActor
private final class StoreEngagementPersistenceSpy: EngagementPersisting {
    private var history = EngagementHistory(
        successfulConnectionCount: 2,
        usageDayCount: 1,
        lastUsageDay: nil,
        lastReviewRequest: nil
    )

    func loadHistory() -> EngagementHistory {
        history
    }

    func saveHistory(_ history: EngagementHistory) {
        self.history = history
    }
}

@MainActor
struct StoreManagerEffectsLiveTests {
    @Test
    func paywallSuppressesSessionReviewAndPurchaseCanRequestOne() {
        let tracker = makeEngagementTracker()
        let effects = StoreManagerEffects.live(engagementTracker: tracker)
        let manager = StoreManager(client: StoreClientFake(), effects: effects)
        tracker.recordSuccessfulConnection(id: UUID())

        manager.notePaywallPresented()
        tracker.noteTerminalSessionEnded(otherTerminalsActive: false)
        #expect(tracker.reviewRequestToken == 0)

        manager.requestReviewAfterPurchase()
        #expect(tracker.reviewRequestToken == 1)
    }

    private func makeEngagementTracker() -> EngagementTracker {
        EngagementTracker(
            dependencies: EngagementTrackerDependencies(
                persistence: StoreEngagementPersistenceSpy(),
                now: { Date(timeIntervalSince1970: 1_700_000_000) },
                startOfDay: { $0 },
                applicationIsActive: { true }
            )
        )
    }
}
