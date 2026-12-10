import Foundation

extension EngagementTrackerDependencies {
    static func live(
        defaults: UserDefaults,
        now: @escaping () -> Date,
        calendar: Calendar,
        applicationIsActive: @escaping @MainActor @Sendable () -> Bool
    ) -> Self {
        EngagementTrackerDependencies(
            persistence: UserDefaultsEngagementPersistence(defaults: defaults),
            now: now,
            startOfDay: { calendar.startOfDay(for: $0) },
            applicationIsActive: applicationIsActive
        )
    }
}
