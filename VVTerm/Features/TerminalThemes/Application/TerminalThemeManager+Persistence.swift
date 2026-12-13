import Foundation
import Combine
import os.log

extension TerminalThemeManager {
    func sanitizeThemeName(_ name: String) -> String {
        var sanitized = name.replacingOccurrences(of: "/", with: "-")
        sanitized = sanitized.replacingOccurrences(of: "\\", with: "-")
        sanitized = sanitized.replacingOccurrences(of: ":", with: "-")
        sanitized = String(sanitized.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) ? " " : Character($0)
        })
        let trimmed = sanitized.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == "." || trimmed == ".." ? "" : trimmed
    }

    func uniqueThemeName(from baseName: String, excludingThemeID: UUID? = nil) -> String {
        let builtIn = Set(
            dependencies.builtInThemeCatalog.themeNames().map(normalizedThemeNameKey(_:))
        )
        let existing = Set(
            customThemes
                .filter { !$0.isDeleted && $0.id != excludingThemeID }
                .map { normalizedThemeNameKey($0.name) }
        )
        let maxLength = 80

        var root = String(baseName.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        if root.isEmpty { root = "Custom Theme" }

        if !builtIn.contains(normalizedThemeNameKey(root)) &&
            !existing.contains(normalizedThemeNameKey(root)) {
            return root
        }

        var index = 2
        while true {
            let suffix = " \(index)"
            let availableRootLength = max(1, maxLength - suffix.count)
            let candidateRoot = String(root.prefix(availableRootLength)).trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate = "\(candidateRoot)\(suffix)"
            if !builtIn.contains(normalizedThemeNameKey(candidate)) &&
                !existing.contains(normalizedThemeNameKey(candidate)) {
                return candidate
            }
            index += 1
        }
    }

    private func normalizedThemeNameKey(_ name: String) -> String {
        name
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
    }

    func migrateSelectionsForRenamedTheme(from oldName: String, to newName: String) {
        guard oldName != newName else { return }
        let selection = currentPreferenceSnapshot()
        let migratedSelection = TerminalThemeSelection(
            darkThemeName: selection.darkThemeName == oldName
                ? newName
                : selection.darkThemeName,
            lightThemeName: selection.lightThemeName == oldName
                ? newName
                : selection.lightThemeName,
            usePerAppearanceTheme: selection.usePerAppearanceTheme
        )
        guard migratedSelection != selection else { return }
        persistence.saveSelection(migratedSelection)
    }

    func observeThemePreferenceChanges(cleanup: TerminalThemeObserverCleanup) {
        let observer = dependencies.preferenceChanges.observeChanges { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleThemePreferenceChange()
            }
        }
        cleanup.registerPreferenceObserver(observer)
    }

    func observeSyncLifecycle(cleanup: TerminalThemeObserverCleanup) {
        let observerID = dependencies.syncLifecycle.observe { [weak self] event in
            self?.handleSyncLifecycleEvent(event)
        }
        cleanup.registerLifecycleObserver(observerID)
    }

    private func handleThemePreferenceChange() {
        guard !isApplyingRemotePreference else { return }
        let storedSelection = currentPreferenceSnapshot()
        let snapshot = normalizedSelection(storedSelection)
        let selectionChanged = snapshot != lastKnownPreferenceSnapshot
        lastKnownPreferenceSnapshot = snapshot
        if snapshot != storedSelection {
            persistence.saveSelection(snapshot)
        }
        guard selectionChanged else { return }
        refreshActiveAppearance()

        let now = dependencies.now()
        persistence.savePreferenceUpdatedAt(now)
        schedulePreferenceCloudSync(
            TerminalThemePreference(
                darkThemeName: snapshot.darkThemeName,
                lightThemeName: snapshot.lightThemeName,
                usePerAppearanceTheme: snapshot.usePerAppearanceTheme,
                updatedAt: now
            )
        )
    }

    func currentPreferenceSnapshot() -> TerminalThemeSelection {
        persistence.loadSelection()
    }

    func normalizedSelection(
        _ selection: TerminalThemeSelection
    ) -> TerminalThemeSelection {
        let storedThemeNames = customThemes.filter { !$0.isDeleted }.map(\.name)
        let available = Set(dependencies.builtInThemeCatalog.themeNames() + storedThemeNames)
        return TerminalThemeSelection(
            darkThemeName: available.contains(selection.darkThemeName)
                ? selection.darkThemeName
                : "Aizen Dark",
            lightThemeName: available.contains(selection.lightThemeName)
                ? selection.lightThemeName
                : "Aizen Light",
            usePerAppearanceTheme: selection.usePerAppearanceTheme
        )
    }

    func applyLocalSelection(_ requested: TerminalThemeSelection) {
        let selection = normalizedSelection(requested)
        guard selection != themeSelection else { return }

        themeSelection = selection
        lastKnownPreferenceSnapshot = selection
        persistence.saveSelection(selection)
        _ = activateAppearance(activeAppearanceSnapshot.activeAppearance)

        guard dependencies.startsSynchronization else { return }
        let now = dependencies.now()
        persistence.savePreferenceUpdatedAt(now)
        schedulePreferenceCloudSync(
            TerminalThemePreference(
                darkThemeName: selection.darkThemeName,
                lightThemeName: selection.lightThemeName,
                usePerAppearanceTheme: selection.usePerAppearanceTheme,
                updatedAt: now
            )
        )
    }

    private func localPreferenceUpdatedAt() -> Date {
        persistence.loadPreferenceUpdatedAt()
    }

    private func schedulePreferenceCloudSync(_ preference: TerminalThemePreference) {
        pendingPreferenceSyncTask?.cancel()
        let waitForPreferenceSyncDebounce = dependencies.waitForPreferenceSyncDebounce
        let isSyncEnabled = dependencies.isSyncEnabled
        let mutationQueue = dependencies.mutationQueue
        let logger = logger
        pendingPreferenceSyncTask = Task { [waitForPreferenceSyncDebounce, isSyncEnabled, mutationQueue, preference, logger] in
            try? await waitForPreferenceSyncDebounce()
            guard !Task.isCancelled else { return }
            guard !Task.isCancelled, isSyncEnabled() else { return }
            do {
                try mutationQueue.enqueueTerminalThemePreferenceUpsert(preference)
            } catch {
                logger.error(
                    "Failed to persist terminal theme preference sync: \(error.localizedDescription)"
                )
                return
            }
            guard !Task.isCancelled, isSyncEnabled() else { return }
            await mutationQueue.drainPendingMutations()
        }
    }

    func pushThemeToCloud(_ theme: TerminalTheme) {
        let isSyncEnabled = dependencies.isSyncEnabled
        let mutationQueue = dependencies.mutationQueue
        let logger = logger
        Task { @MainActor [isSyncEnabled, mutationQueue, theme, logger] in
            guard isSyncEnabled() else { return }
            do {
                try mutationQueue.enqueueTerminalThemeUpsert(theme)
            } catch {
                logger.error(
                    "Failed to persist terminal theme sync: \(error.localizedDescription)"
                )
                return
            }
            guard !Task.isCancelled, isSyncEnabled() else { return }
            await mutationQueue.drainPendingMutations()
        }
    }

    func makeCloudSyncTask() -> Task<Void, Never> {
        Task { [weak self] in
            do {
                try await Self.synchronizeWithCloud { self }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self, self.dependencies.isSyncEnabled() else { return }
                self.logger.warning("Custom theme CloudKit sync failed: \(error.localizedDescription)")
            }
        }
    }

    static func synchronizeWithCloud(owner: () -> TerminalThemeManager?) async throws {
        try Task.checkCancellation()
        guard let dependencies = owner()?.dependencies, dependencies.isSyncEnabled() else { return }
        guard let localThemesSnapshot = owner()?.customThemes else { return }
        let remoteThemes = try await dependencies.cloud.fetchTerminalThemes()
        try Task.checkCancellation()
        guard dependencies.isSyncEnabled() else { throw CancellationError() }
        try owner()?.applyRemoteThemesAndEnqueueMissing(
            remoteThemes,
            localThemesSnapshot: localThemesSnapshot,
            mutationQueue: dependencies.mutationQueue
        )

        let remotePreference = try await dependencies.cloud.fetchTerminalThemePreference()
        try Task.checkCancellation()
        guard dependencies.isSyncEnabled() else { throw CancellationError() }
        try owner()?.applyRemotePreferenceOrEnqueueLocal(
            remotePreference,
            mutationQueue: dependencies.mutationQueue
        )

        await dependencies.mutationQueue.drainPendingMutations()
    }

    private func applyRemoteThemesAndEnqueueMissing(
        _ remoteThemes: [TerminalTheme],
        localThemesSnapshot: [TerminalTheme],
        mutationQueue: any TerminalThemeMutationQueue
    ) throws {
        var remoteByID: [UUID: TerminalTheme] = [:]
        for remoteTheme in remoteThemes {
            guard let validTheme = try? TerminalThemeValidator.validateStoredTheme(remoteTheme) else {
                continue
            }
            if let existing = remoteByID[validTheme.id],
               existing.updatedAt >= validTheme.updatedAt {
                continue
            }
            remoteByID[validTheme.id] = validTheme
        }

        mergeRemoteThemes(remoteThemes)

        for localTheme in localThemesSnapshot {
            if let remoteTheme = remoteByID[localTheme.id],
               remoteTheme.updatedAt >= localTheme.updatedAt {
                continue
            }
            try mutationQueue.enqueueTerminalThemeUpsert(localTheme)
        }
    }

    private func applyRemotePreferenceOrEnqueueLocal(
        _ remotePreference: TerminalThemePreference?,
        mutationQueue: any TerminalThemeMutationQueue
    ) throws {
        if let remotePreference {
            applyRemotePreferenceIfNewer(remotePreference)
            return
        }

        let localUpdatedAt = localPreferenceUpdatedAt()
        let seedUpdatedAt: Date
        if localUpdatedAt == .distantPast {
            seedUpdatedAt = dependencies.now()
            persistence.savePreferenceUpdatedAt(seedUpdatedAt)
        } else {
            seedUpdatedAt = localUpdatedAt
        }

        let selection = currentPreferenceSnapshot()
        try mutationQueue.enqueueTerminalThemePreferenceUpsert(
            TerminalThemePreference(
                darkThemeName: selection.darkThemeName,
                lightThemeName: selection.lightThemeName,
                usePerAppearanceTheme: selection.usePerAppearanceTheme,
                updatedAt: seedUpdatedAt
            )
        )
    }

    private func handleSyncLifecycleEvent(_ event: CloudKitSyncLifecycleEvent) {
        switch event {
        case .foreground, .syncEnabled:
            startupSyncTask?.cancel()
            startupSyncTask = nil
            lifecycleSyncTask?.cancel()
            lifecycleSyncTask = makeCloudSyncTask()
        case .syncDisabled:
            pendingPreferenceSyncTask?.cancel()
            pendingPreferenceSyncTask = nil
            startupSyncTask?.cancel()
            startupSyncTask = nil
            lifecycleSyncTask?.cancel()
            lifecycleSyncTask = nil
        }
    }

    private func mergeRemoteThemes(_ remoteThemes: [TerminalTheme]) {
        customThemes = TerminalThemeMergePolicy.merge(local: customThemes, remote: remoteThemes)
        saveThemes()
        syncCustomThemeFiles()
        ensureThemeSelectionIsValid()
        refreshActiveAppearance()
    }

    private func applyRemotePreferenceIfNewer(_ preference: TerminalThemePreference) {
        let localUpdatedAt = localPreferenceUpdatedAt()
        guard preference.updatedAt > localUpdatedAt else { return }

        isApplyingRemotePreference = true
        persistence.saveSelection(
            TerminalThemeSelection(
                darkThemeName: preference.darkThemeName,
                lightThemeName: preference.lightThemeName,
                usePerAppearanceTheme: preference.usePerAppearanceTheme
            )
        )
        persistence.savePreferenceUpdatedAt(preference.updatedAt)
        isApplyingRemotePreference = false

        ensureThemeSelectionIsValid()
        lastKnownPreferenceSnapshot = currentPreferenceSnapshot()
        refreshActiveAppearance()
    }

    func resolvedTheme(
        preferred: String,
        fallback: String
    ) -> ResolvedTerminalTheme {
        let name = applicationThemeName(preferred: preferred, fallback: fallback)
        let palette: TerminalThemePalette
        if let customTheme = customThemes.first(where: {
            !$0.isDeleted && $0.canApply && $0.name == name
        }) {
            palette = dependencies.paletteResolver.palette(
                forThemeContent: customTheme.content
            )
        } else {
            palette = dependencies.paletteResolver.palette(forThemeNamed: name)
        }
        return ResolvedTerminalTheme(
            name: name,
            palette: palette
        )
    }

    func refreshActiveAppearance() {
        let selection = currentPreferenceSnapshot()
        if themeSelection != selection {
            themeSelection = selection
        }
        _ = activateAppearance(activeAppearanceSnapshot.activeAppearance)
    }
}
