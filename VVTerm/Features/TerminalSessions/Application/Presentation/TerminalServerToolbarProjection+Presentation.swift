import Combine
import Foundation

@MainActor
final class TerminalPaneTitleStore: ObservableObject {
    @Published var runtimeTitles: [UUID: String] = [:]
    @Published private(set) var overrides: [UUID: String] = [:]

    @discardableResult
    func setRuntimeTitle(_ title: String, for paneId: UUID) -> Bool {
        guard runtimeTitles[paneId] != title else { return false }
        runtimeTitles[paneId] = title
        return true
    }

    func setOverride(_ title: String?, for paneId: UUID) {
        if let title, !title.isEmpty {
            guard overrides[paneId] != title else { return }
            overrides[paneId] = title
        } else if overrides[paneId] != nil {
            overrides.removeValue(forKey: paneId)
        }
    }

    func removePane(_ paneId: UUID) {
        if runtimeTitles[paneId] != nil {
            runtimeTitles.removeValue(forKey: paneId)
        }
        if overrides[paneId] != nil {
            overrides.removeValue(forKey: paneId)
        }
    }

    func removeAllRuntimeTitles() {
        guard !runtimeTitles.isEmpty else { return }
        runtimeTitles.removeAll()
    }

    func reset() {
        if !runtimeTitles.isEmpty {
            runtimeTitles.removeAll()
        }
        if !overrides.isEmpty {
            overrides.removeAll()
        }
    }

    func displayTitle(forPane paneId: UUID, fallback: String? = nil) -> String? {
        overrides[paneId] ?? runtimeTitles[paneId] ?? fallback
    }

    func displayTitle(for tab: TerminalTab) -> String {
        overrides[tab.focusedPaneId]
            ?? runtimeTitles[tab.focusedPaneId]
            ?? overrides[tab.rootPaneId]
            ?? runtimeTitles[tab.rootPaneId]
            ?? tab.title
    }
}

@MainActor
final class TerminalSessionNavigationProjection: ObservableObject {
    @Published var state: TerminalSessionNavigationState
    private var cancellable: AnyCancellable?

    init(sessionState: TerminalSessionStateStore) {
        state = sessionState.navigationState
        cancellable = sessionState.navigationChanges
            .sink { [weak self] state in
                guard self?.state != state else { return }
                self?.state = state
            }
    }
}

@MainActor
final class TerminalPanePresentationProjection: ObservableObject {
    @Published var state: TerminalPanePresentationState?
    private var cancellable: AnyCancellable?

    init(paneId: UUID, sessionState: TerminalSessionStateStore) {
        state = sessionState.presentationState(for: paneId)
        cancellable = sessionState.presentationChanges(for: paneId)
            .sink { [weak self] state in
                guard self?.state != state else { return }
                self?.state = state
            }
    }
}

struct TerminalServerContentState: Equatable {
    let tabs: [TerminalTab]
    let selectedTabId: UUID?
    let selectedView: ConnectionViewTabID?
    let splitZoomedTabIds: Set<UUID>
}

struct TerminalServerToolbarTabItem: Equatable, Identifiable {
    let id: UUID
    let title: String
    let connectionState: ConnectionState?
    let paneCount: Int
}

struct TerminalServerToolbarTabStripState: Equatable {
    let items: [TerminalServerToolbarTabItem]
    let selectedTabId: UUID?
}

#if os(iOS)
struct TerminalServerFloatingControlState: Equatable {
    let focusedPaneId: UUID?
    let findNavigatorIsVisible: Bool
    let voicePresentation: TerminalVoicePresentationState
}
#endif

@MainActor
final class TerminalServerContentProjection: ObservableObject {
    @Published var state: TerminalServerContentState

    init(state: TerminalServerContentState) {
        self.state = state
    }

    func update(_ state: TerminalServerContentState) {
        guard self.state != state else { return }
        self.state = state
    }
}

@MainActor
final class TerminalServerToolbarTabStripProjection: ObservableObject {
    @Published var state: TerminalServerToolbarTabStripState

    init(state: TerminalServerToolbarTabStripState) {
        self.state = state
    }

    func update(_ state: TerminalServerToolbarTabStripState) {
        guard self.state != state else { return }
        self.state = state
    }
}

#if os(iOS)
@MainActor
final class TerminalServerFloatingControlProjection: ObservableObject {
    @Published var state: TerminalServerFloatingControlState

    init(state: TerminalServerFloatingControlState) {
        self.state = state
    }

    func update(_ state: TerminalServerFloatingControlState) {
        guard self.state != state else { return }
        self.state = state
    }
}
#endif
