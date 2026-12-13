#if os(iOS)
import SwiftUI

extension ServerWidgetRoute {
    @MainActor
    func request(
        for server: Server, configuration: ConnectionViewTabConfiguration,
        terminalID: UUID?, fileID: UUID?
    ) -> SessionListActions.Request? {
        guard id == server.id else { return nil }
        let view: ConnectionViewTabID = switch destination {
        case .terminal: .terminal
        case .files: .files
        case .stats: .stats
        }
        guard configuration.forConnection(server.connectionMode).visibleTabs.contains(view) else { return nil }
        switch view {
        case .terminal:
            if let terminalID { return .select(.terminal(serverID: id, tabID: terminalID)) }
        case .files:
            if let fileID { return .select(.files(serverID: id, tabID: fileID)) }
        case .stats: break
        }
        return .open(id, view)
    }
}

struct ServerWidgetNavigation: ViewModifier {
    @EnvironmentObject private var lock: AppLockManager
    @EnvironmentObject private var store: StoreManager
    @EnvironmentObject private var servers: ServerManager
    @EnvironmentObject private var tabs: ViewTabConfigurationManager
    private enum Request: Equatable {
        case server(ServerWidgetRoute)
        case plans
    }

    @State private var pending: Request?
    @State private var showingPlans = false
    @State private var unavailable: LocalizedStringKey?
    let actions: SessionListActions
    let onOpen: (Server) -> Void
    let onLocked: (Server) -> Void
    let onLimit: () -> Void

    private var ready: Request? {
        guard let pending, !lock.isAppLocked else { return nil }
        guard case .server(let route) = pending else { return pending }
        if let server = servers.stateStore.server(withID: route.id) {
            // A cold launch can open a free server before StoreKit finishes.
            if store.accessState == .checking, servers.isServerLocked(server, hasProAccess: false) {
                return nil
            }
        } else if servers.stateStore.isLoading {
            return nil
        }
        return pending
    }

    func body(content: Content) -> some View {
        content
            .onOpenURL { url in
                if url == ServerWidgetData.plansURL {
                    pending = .plans
                } else if let route = ServerWidgetRoute(url: url) {
                    showingPlans = false
                    pending = .server(route)
                }
            }
            .task(id: ready) {
                guard let request = ready else { return }
                defer { if !Task.isCancelled, pending == request { pending = nil } }
                switch request {
                case .plans: showingPlans = true
                case .server(let route): await open(route)
                }
            }
            .proUpgradePresentation(isPresented: $showingPlans)
            .alert(Text(unavailable ?? "Unavailable"), isPresented: Binding(
                get: { unavailable != nil }, set: { if !$0 { unavailable = nil } }
            )) { Button("OK", role: .cancel) {} }
    }

    private func open(_ route: ServerWidgetRoute) async {
        let id = route.id
        guard let server = servers.stateStore.server(withID: id) else {
            unavailable = "Server no longer exists."
            return
        }
        guard !servers.isServerLocked(server, hasProAccess: store.allowsProFeatures) else {
            onLocked(server)
            return
        }
        guard let request = route.request(
            for: server, configuration: tabs.configuration,
            terminalID: actions.tabManager.sessionState.selectedTab(for: id)?.id,
            fileID: actions.fileTabs.selectedTab(for: id)?.id
        ) else {
            unavailable = "Unavailable"
            return
        }
        do {
            guard try await actions.perform(request, for: server, appLock: lock, store: store, servers: servers),
                  !Task.isCancelled, !lock.isAppLocked, pending == .server(route),
                  let current = servers.stateStore.server(withID: id) else { return }
            onOpen(current)
        } catch is SessionListActions.OpenError {
            if !Task.isCancelled { onLimit() }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { unavailable = "Unavailable" }
        }
    }
}
#endif
