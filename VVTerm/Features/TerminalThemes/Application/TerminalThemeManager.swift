//
//  TerminalThemeManager.swift
//  VVTerm
//

import Foundation
import Combine
import os.log

nonisolated enum TerminalThemeSelectionTarget: CaseIterable, Hashable, Sendable {
    case dark
    case light
    case both
}

nonisolated struct TerminalThemeObserverCleanupRequest: Sendable {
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
final class TerminalThemeObserverCleanup {
    private let preferenceChanges: any TerminalThemePreferenceChangeSource
    private let syncLifecycle: any TerminalThemeSyncLifecycle
    private var preferenceObserver: NSObjectProtocol?
    private var lifecycleObserverID: UUID?

    init(
        preferenceChanges: any TerminalThemePreferenceChangeSource,
        syncLifecycle: any TerminalThemeSyncLifecycle
    ) {
        self.preferenceChanges = preferenceChanges
        self.syncLifecycle = syncLifecycle
    }

    var request: TerminalThemeObserverCleanupRequest {
        TerminalThemeObserverCleanupRequest { [self] in
            removeObservers()
        }
    }

    func registerPreferenceObserver(_ observer: NSObjectProtocol) {
        preferenceObserver = observer
    }

    func registerLifecycleObserver(_ id: UUID) {
        lifecycleObserverID = id
    }

    private func removeObservers() {
        if let preferenceObserver {
            preferenceChanges.removeObserver(preferenceObserver)
            self.preferenceObserver = nil
        }
        if let lifecycleObserverID {
            syncLifecycle.removeObserver(lifecycleObserverID)
            self.lifecycleObserverID = nil
        }
    }
}

@MainActor
final class TerminalThemeManager: ObservableObject {
    @Published var customThemes: [TerminalTheme] = []
    @Published var themeSelection: TerminalThemeSelection
    @Published private(set) var activeAppearanceSnapshot: TerminalAppearanceSnapshot = .fallback

    let dependencies: TerminalThemeManagerDependencies
    private let observerCleanupRequest: TerminalThemeObserverCleanupRequest
    let logger = Logger(subsystem: "app.vivy.vvterm", category: "TerminalThemeManager")

    var lastKnownPreferenceSnapshot: TerminalThemeSelection
    var isApplyingRemotePreference = false
    var pendingPreferenceSyncTask: Task<Void, Never>?
    var startupSyncTask: Task<Void, Never>?
    var lifecycleSyncTask: Task<Void, Never>?

    var persistence: any TerminalThemePersistence { dependencies.persistence }

    init(dependencies: TerminalThemeManagerDependencies) {
        self.dependencies = dependencies
        let observerCleanup = TerminalThemeObserverCleanup(
            preferenceChanges: dependencies.preferenceChanges,
            syncLifecycle: dependencies.syncLifecycle
        )
        self.observerCleanupRequest = observerCleanup.request
        let initialSelection = dependencies.persistence.loadSelection()
        self.themeSelection = initialSelection
        self.lastKnownPreferenceSnapshot = initialSelection

        loadThemes()
        syncCustomThemeFiles()
        ensureThemeSelectionIsValid()
        refreshActiveAppearance()
        guard dependencies.startsSynchronization else { return }

        observeThemePreferenceChanges(cleanup: observerCleanup)
        observeSyncLifecycle(cleanup: observerCleanup)
        startupSyncTask = makeCloudSyncTask()
    }

    deinit {
        pendingPreferenceSyncTask?.cancel()
        startupSyncTask?.cancel()
        lifecycleSyncTask?.cancel()
        observerCleanupRequest.perform()
    }

    func refreshFromCloud() async throws {
        startupSyncTask?.cancel()
        startupSyncTask = nil
        lifecycleSyncTask?.cancel()
        lifecycleSyncTask = nil
        try await Self.synchronizeWithCloud { self }
    }

    var customThemeNames: [String] {
        customThemes
            .filter { !$0.isDeleted && $0.canApply }
            .map(\.name)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var builtInThemeNames: [String] {
        dependencies.builtInThemeCatalog.themeNames()
    }

    func applicationThemeName(preferred: String, fallback: String) -> String {
        guard let customTheme = customThemes.first(where: {
            !$0.isDeleted && $0.name == preferred
        }) else {
            return preferred
        }
        return customTheme.canApply ? preferred : fallback
    }

    func selectTheme(
        named themeName: String,
        for target: TerminalThemeSelectionTarget
    ) {
        let current = themeSelection
        let requested: TerminalThemeSelection
        switch target {
        case .dark:
            requested = TerminalThemeSelection(
                darkThemeName: themeName,
                lightThemeName: current.lightThemeName,
                usePerAppearanceTheme: current.usePerAppearanceTheme
            )
        case .light:
            requested = TerminalThemeSelection(
                darkThemeName: current.darkThemeName,
                lightThemeName: themeName,
                usePerAppearanceTheme: current.usePerAppearanceTheme
            )
        case .both:
            requested = TerminalThemeSelection(
                darkThemeName: themeName,
                lightThemeName: themeName,
                usePerAppearanceTheme: current.usePerAppearanceTheme
            )
        }

        applyLocalSelection(requested)
    }

    func setUsesPerAppearanceTheme(_ enabled: Bool) {
        applyLocalSelection(
            TerminalThemeSelection(
                darkThemeName: themeSelection.darkThemeName,
                lightThemeName: themeSelection.lightThemeName,
                usePerAppearanceTheme: enabled
            )
        )
    }

    func appearanceSnapshot(
        for activeAppearance: TerminalColorAppearance
    ) -> TerminalAppearanceSnapshot {
        let darkTheme = resolvedTheme(
            preferred: themeSelection.darkThemeName,
            fallback: "Aizen Dark"
        )
        let lightTheme = themeSelection.usePerAppearanceTheme
            ? resolvedTheme(
                preferred: themeSelection.lightThemeName,
                fallback: "Aizen Light"
            )
            : darkTheme

        return TerminalAppearanceSnapshot(
            activeAppearance: activeAppearance,
            lightTheme: lightTheme,
            darkTheme: darkTheme
        )
    }

    @discardableResult
    func activateAppearance(
        _ appearance: TerminalColorAppearance
    ) -> TerminalAppearanceSnapshot {
        let snapshot = appearanceSnapshot(for: appearance)
        if activeAppearanceSnapshot != snapshot {
            activeAppearanceSnapshot = snapshot
        }

        let backgroundHex = snapshot.activeTheme.palette.backgroundHex
        persistence.cacheActiveBackgroundHex(backgroundHex)
        return snapshot
    }

    func suggestThemeName(from sourceName: String?) -> String {
        let trimmed = sourceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            return uniqueThemeName(from: "Custom Theme")
        }
        let sanitized = sanitizeThemeName(trimmed)
        return uniqueThemeName(from: sanitized.isEmpty ? "Custom Theme" : sanitized)
    }

    func createCustomTheme(name: String, content: String) throws -> TerminalTheme {
        let normalizedContent = try TerminalThemeValidator.validateAndNormalizeThemeContent(content)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TerminalThemeValidationError.invalidName }
        let sanitized = sanitizeThemeName(trimmed)
        guard !sanitized.isEmpty else { throw TerminalThemeValidationError.invalidName }
        let finalName = try TerminalThemeValidator.validateAndNormalizeThemeName(
            uniqueThemeName(from: sanitized)
        )

        let theme = TerminalTheme(
            name: finalName,
            content: normalizedContent,
            updatedAt: dependencies.now(),
            deletedAt: nil
        )

        customThemes.append(theme)
        saveThemes()
        syncCustomThemeFiles()
        ensureThemeSelectionIsValid()
        refreshActiveAppearance()
        pushThemeToCloud(theme)
        return theme
    }

    @discardableResult
    func duplicateCustomTheme(id: UUID) throws -> TerminalTheme {
        guard let source = customThemes.first(where: { $0.id == id && !$0.isDeleted }) else {
            throw TerminalThemeValidationError.themeNotFound
        }
        return try createCustomTheme(name: source.name, content: source.content)
    }

    @discardableResult
    func updateCustomTheme(id: UUID, name: String, content: String) throws -> TerminalTheme {
        guard let index = customThemes.firstIndex(where: { $0.id == id && !$0.isDeleted }) else {
            throw TerminalThemeValidationError.themeNotFound
        }

        let normalizedContent = try TerminalThemeValidator.validateAndNormalizeThemeContent(content)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TerminalThemeValidationError.invalidName }

        let sanitized = sanitizeThemeName(trimmed)
        guard !sanitized.isEmpty else { throw TerminalThemeValidationError.invalidName }

        let previousName = customThemes[index].name
        let finalName = try TerminalThemeValidator.validateAndNormalizeThemeName(
            uniqueThemeName(from: sanitized, excludingThemeID: id)
        )
        let now = dependencies.now()

        customThemes[index].name = finalName
        customThemes[index].content = normalizedContent
        customThemes[index].updatedAt = now
        customThemes[index].deletedAt = nil

        migrateSelectionsForRenamedTheme(from: previousName, to: finalName)
        saveThemes()
        syncCustomThemeFiles()
        ensureThemeSelectionIsValid()
        refreshActiveAppearance()
        pushThemeToCloud(customThemes[index])

        return customThemes[index]
    }

    func deleteCustomTheme(named name: String) {
        guard let index = customThemes.firstIndex(where: { $0.name == name && !$0.isDeleted }) else {
            return
        }

        deleteTheme(at: index)
    }

    func deleteCustomTheme(id: UUID) {
        guard let index = customThemes.firstIndex(where: { $0.id == id && !$0.isDeleted }) else {
            return
        }

        deleteTheme(at: index)
    }

    private func deleteTheme(at index: Int) {
        let now = dependencies.now()
        customThemes[index].deletedAt = now
        customThemes[index].updatedAt = now
        saveThemes()
        syncCustomThemeFiles()
        ensureThemeSelectionIsValid()
        refreshActiveAppearance()
        pushThemeToCloud(customThemes[index])
    }

    private func loadThemes() {
        do {
            customThemes = try persistence.loadCustomThemes()
        } catch {
            customThemes = []
            logger.error("Failed to load custom themes: \(error.localizedDescription)")
        }
    }

    func saveThemes() {
        do {
            try persistence.saveCustomThemes(customThemes)
        } catch {
            logger.error("Failed to save custom themes: \(error.localizedDescription)")
        }
    }

    func syncCustomThemeFiles() {
        defer { dependencies.paletteResolver.invalidateCache() }

        do {
            try dependencies.themeFiles.synchronize(customThemes)
        } catch {
            logger.error("Failed to sync custom theme files: \(error.localizedDescription)")
        }
    }

    func ensureThemeSelectionIsValid() {
        let selection = currentPreferenceSnapshot()
        let correctedSelection = normalizedSelection(selection)

        if correctedSelection != selection {
            persistence.saveSelection(correctedSelection)
            lastKnownPreferenceSnapshot = correctedSelection
        }
    }
}
