import Combine
import XCTest
@testable import VVTerm

@MainActor
final class TerminalThemeCloudStub: TerminalThemeCloudClient {
    var themes: [TerminalTheme] = []
    var preference: TerminalThemePreference?
    private(set) var themeFetchCount = 0
    var onThemeFetch: (() -> Void)?
    var themesHandler: (() async throws -> [TerminalTheme])?

    func fetchTerminalThemes() async throws -> [TerminalTheme] {
        themeFetchCount += 1
        onThemeFetch?()
        if let themesHandler {
            return try await themesHandler()
        }
        return themes
    }

    func fetchTerminalThemePreference() async throws -> TerminalThemePreference? {
        preference
    }
}

@MainActor
final class TerminalThemeMutationQueueSpy: TerminalThemeMutationQueue {
    private(set) var enqueuedThemes: [TerminalTheme] = []
    private(set) var enqueuedPreferences: [TerminalThemePreference] = []
    private(set) var drainCount = 0
    var onPreferenceEnqueue: (() -> Void)?
    var onDrain: (() -> Void)?
    var enqueueError: Error?

    func enqueueTerminalThemeUpsert(_ theme: TerminalTheme) throws {
        if let enqueueError { throw enqueueError }
        enqueuedThemes.append(theme)
    }

    func enqueueTerminalThemePreferenceUpsert(_ preference: TerminalThemePreference) throws {
        onPreferenceEnqueue?()
        if let enqueueError { throw enqueueError }
        enqueuedPreferences.append(preference)
    }

    func drainPendingMutations() async {
        drainCount += 1
        onDrain?()
    }

    func reset() {
        enqueuedThemes.removeAll()
        enqueuedPreferences.removeAll()
        drainCount = 0
        onPreferenceEnqueue = nil
        onDrain = nil
        enqueueError = nil
    }
}

enum TerminalThemeMutationQueueTestError: Error {
    case rejected
}

@MainActor
final class TerminalThemeSyncLifecycleStub: TerminalThemeSyncLifecycle {
    private var observers: [UUID: (CloudKitSyncLifecycleEvent) -> Void] = [:]
    private(set) var removedObserverIDs: [UUID] = []
    var onRemove: (() -> Void)?

    func observe(
        _ observer: @escaping (CloudKitSyncLifecycleEvent) -> Void
    ) -> UUID {
        let id = UUID()
        observers[id] = observer
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
        removedObserverIDs.append(id)
        onRemove?()
    }

    func publish(_ event: CloudKitSyncLifecycleEvent) {
        for observer in observers.values {
            observer(event)
        }
    }
}

@MainActor
final class TerminalThemePreferenceChangeSourceStub: TerminalThemePreferenceChangeSource {
    private final class ObserverToken: NSObject {}

    private var observers: [ObjectIdentifier: @MainActor @Sendable () -> Void] = [:]
    private(set) var removeCount = 0
    var onRemove: (() -> Void)?

    func observeChanges(
        _ observer: @escaping @MainActor @Sendable () -> Void
    ) -> NSObjectProtocol {
        let token = ObserverToken()
        observers[ObjectIdentifier(token)] = observer
        return token
    }

    func removeObserver(_ observer: NSObjectProtocol) {
        guard let object = observer as? AnyObject else { return }
        observers.removeValue(forKey: ObjectIdentifier(object))
        removeCount += 1
        onRemove?()
    }

    func publish() {
        for observer in observers.values {
            observer()
        }
    }
}

@MainActor
final class TerminalThemePersistenceSpy: TerminalThemePersistence {
    var themes: [TerminalTheme]
    var selection: TerminalThemeSelection
    var preferenceUpdatedAt: Date
    private(set) var savedThemeSnapshots: [[TerminalTheme]] = []
    private(set) var savedSelections: [TerminalThemeSelection] = []
    private(set) var cachedBackgroundHexes: [String] = []

    init(
        themes: [TerminalTheme] = [],
        selection: TerminalThemeSelection = TerminalThemeSelection(
            darkThemeName: "Aizen Dark",
            lightThemeName: "Aizen Light",
            usePerAppearanceTheme: true
        ),
        preferenceUpdatedAt: Date = .distantPast
    ) {
        self.themes = themes
        self.selection = selection
        self.preferenceUpdatedAt = preferenceUpdatedAt
    }

    func loadCustomThemes() throws -> [TerminalTheme] {
        themes
    }

    func saveCustomThemes(_ themes: [TerminalTheme]) throws {
        self.themes = themes
        savedThemeSnapshots.append(themes)
    }

    func loadSelection() -> TerminalThemeSelection {
        selection
    }

    func saveSelection(_ selection: TerminalThemeSelection) {
        self.selection = selection
        savedSelections.append(selection)
    }

    func loadPreferenceUpdatedAt() -> Date {
        preferenceUpdatedAt
    }

    func savePreferenceUpdatedAt(_ date: Date) {
        preferenceUpdatedAt = date
    }

    func cacheActiveBackgroundHex(_ hex: String) {
        cachedBackgroundHexes.append(hex)
    }
}

@MainActor
final class TerminalThemeFilesSpy: TerminalThemeFileSynchronizing {
    private(set) var synchronizedThemes: [[TerminalTheme]] = []

    func synchronize(_ themes: [TerminalTheme]) throws {
        synchronizedThemes.append(themes)
    }
}

@MainActor
struct BuiltInTerminalThemeCatalogStub: BuiltInTerminalThemeCatalog {
    let names: [String]

    func themeNames() -> [String] {
        names
    }
}

@MainActor
final class TerminalThemePaletteResolverSpy: TerminalThemePaletteResolving {
    let namedPalette: TerminalThemePalette
    let contentPalette: TerminalThemePalette
    private(set) var resolvedNames: [String] = []
    private(set) var resolvedContents: [String] = []
    private(set) var cacheInvalidationCount = 0

    init(
        namedPalette: TerminalThemePalette = .fallback,
        contentPalette: TerminalThemePalette = .fallback
    ) {
        self.namedPalette = namedPalette
        self.contentPalette = contentPalette
    }

    func palette(forThemeNamed name: String) -> TerminalThemePalette {
        resolvedNames.append(name)
        return namedPalette
    }

    func palette(forThemeContent content: String) -> TerminalThemePalette {
        resolvedContents.append(content)
        return contentPalette
    }

    func invalidateCache() {
        cacheInvalidationCount += 1
    }
}

@MainActor
final class TerminalThemeDebounceGate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    var onWait: (() -> Void)?
    var onCancel: (() -> Void)?

    func wait() async throws {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                continuations.append(continuation)
                onWait?()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.onCancel?()
            }
        }
    }

    func releaseAll() {
        let pending = continuations
        continuations.removeAll()
        pending.forEach { $0.resume() }
    }
}

@MainActor
final class TerminalThemeCloudGate {
    private var continuation: CheckedContinuation<[TerminalTheme], Never>?
    var onWait: (() -> Void)?
    var onCancel: (() -> Void)?

    func wait() async throws -> [TerminalTheme] {
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                onWait?()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.onCancel?()
            }
        }
    }

    func resolve(_ themes: [TerminalTheme]) {
        continuation?.resume(returning: themes)
        continuation = nil
    }
}
