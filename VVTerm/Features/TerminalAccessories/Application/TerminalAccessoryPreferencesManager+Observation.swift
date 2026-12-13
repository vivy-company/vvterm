import Foundation
import Combine
import os.log

nonisolated struct TerminalAccessoryObserverCleanupRequest: Sendable {
    let cleanup: @MainActor @Sendable () -> Void

    init(cleanup: @escaping @MainActor @Sendable () -> Void) {
        self.cleanup = cleanup
    }

    func perform() {
        Task { @MainActor in
            cleanup()
        }
    }
}

@MainActor
final class TerminalAccessoryObserverCleanup {
    private let syncLifecycle: any TerminalAccessorySyncLifecycle
    private let resolutionSource: any TerminalAccessoryResolutionSource
    private var lifecycleObserverID: UUID?
    private var resolutionObserverID: UUID?

    init(
        syncLifecycle: any TerminalAccessorySyncLifecycle,
        resolutionSource: any TerminalAccessoryResolutionSource
    ) {
        self.syncLifecycle = syncLifecycle
        self.resolutionSource = resolutionSource
    }

    var request: TerminalAccessoryObserverCleanupRequest {
        TerminalAccessoryObserverCleanupRequest { [self] in
            removeObservers()
        }
    }

    func registerLifecycleObserver(_ id: UUID) {
        lifecycleObserverID = id
    }

    func registerResolutionObserver(_ id: UUID) {
        resolutionObserverID = id
    }

    private func removeObservers() {
        if let lifecycleObserverID {
            syncLifecycle.removeObserver(lifecycleObserverID)
            self.lifecycleObserverID = nil
        }
        if let resolutionObserverID {
            resolutionSource.removeTerminalAccessoryProfileObserver(resolutionObserverID)
            self.resolutionObserverID = nil
        }
    }
}
