import Combine

@MainActor
final class AppIconSettings: ObservableObject {
    // UIKit is ready after startup. Reading its icon during a change can block
    // the main thread until the system confirmation closes.
    private(set) lazy var selected = current()
    @Published private(set) var pending: AppIcon?

    private let current: () -> AppIcon
    private let apply: (AppIcon) async throws -> Void
    let isSupported: () -> Bool

    init(
        current: @escaping () -> AppIcon,
        isSupported: @escaping () -> Bool,
        apply: @escaping (AppIcon) async throws -> Void
    ) {
        self.current = current
        self.isSupported = isSupported
        self.apply = apply
    }

    enum SelectionError: Error {
        case proRequired
    }

    func select(_ icon: AppIcon, access: StoreAccessState) async throws {
        guard pending == nil, isSupported(), icon != selected else { return }
        if icon.collection.requiresPro {
            switch access {
            case .checking: return
            case .free: throw SelectionError.proRequired
            case .pro: break
            }
        }
        pending = icon
        defer {
            selected = current()
            pending = nil
        }
        try await apply(icon)
    }
}
