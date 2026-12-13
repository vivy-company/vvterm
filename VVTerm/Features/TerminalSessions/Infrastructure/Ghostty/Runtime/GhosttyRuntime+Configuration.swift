import Foundation
import Combine
import OSLog

extension GhosttyRuntime {
    /// Reload configuration (call when settings change)
    func reloadConfig() {
        guard let app = self.app else { return }
        clearSurfaceConfigCache()

        // Create new config with updated settings
        guard let config = makeConfig(refreshThemes: true) else { return }

        // Update the app config
        ghostty_app_update_config(app, config)

        // Propagate config to all existing surfaces
        removeReleasedSurfaceReferences()
        for surfaceRef in activeSurfaces {
            if let presentationOverrides = surfaceRef.terminalView?.surfacePresentationOverrides,
               !presentationOverrides.isEmpty,
               let surfaceConfig = cachedSurfaceConfig(for: presentationOverrides) {
                ghostty_surface_update_config(surfaceRef.surface, surfaceConfig)
            } else {
                ghostty_surface_update_config(surfaceRef.surface, config)
            }
        }

        ghostty_config_free(config)

        Ghostty.logger.info("Configuration reloaded and propagated to \(self.activeSurfaces.count) surfaces")

        // Notify views to refresh their rendering
        NotificationCenter.default.post(name: Ghostty.configDidReloadNotification, object: nil)
    }

    func applyConfiguration(_ configuration: Ghostty.RuntimeConfiguration) {
        guard self.configuration != configuration else { return }
        self.configuration = configuration
        guard case .ready = runtimeState else { return }
        reloadConfig()
    }

    func applyAppearance(_ snapshot: TerminalAppearanceSnapshot) {
        guard appearanceSnapshot != snapshot else { return }
        appearanceSnapshot = snapshot
        guard case .ready = runtimeState else { return }
        Ghostty.logger.info(
            "Terminal appearance changed; reloading theme: \(snapshot.activeTheme.name)"
        )
        reloadConfig()
    }

    func updateSurfaceConfig(_ surface: ghostty_surface_t, presentationOverrides: TerminalPresentationOverrides) {
        guard let config = cachedSurfaceConfig(for: presentationOverrides) else { return }
        ghostty_surface_update_config(surface, config)
        Ghostty.logger.info("Updated surface presentation overrides")
    }

    // MARK: - Private Helpers

    private func makeConfig(
        presentationOverrides: TerminalPresentationOverrides = .empty,
        refreshThemes: Bool
    ) -> ghostty_config_t? {
        guard let config = ghostty_config_new() else {
            Ghostty.logger.error("ghostty_config_new failed during reload")
            return nil
        }

        loadConfigIntoGhostty(
            config,
            presentationOverrides: presentationOverrides,
            refreshThemes: refreshThemes
        )
        ghostty_config_finalize(config)
        return config
    }

    private func cachedSurfaceConfig(for presentationOverrides: TerminalPresentationOverrides) -> ghostty_config_t? {
        let fontSize = presentationOverrides.fontSize ?? configuration.fontSize

        if let cachedConfig = surfaceConfigCache[fontSize] {
            return cachedConfig
        }

        guard let config = makeConfig(presentationOverrides: presentationOverrides, refreshThemes: false) else {
            return nil
        }

        surfaceConfigCache[fontSize] = config
        return config
    }

    func clearSurfaceConfigCache() {
        for config in surfaceConfigCache.values {
            ghostty_config_free(config)
        }
        surfaceConfigCache.removeAll()
    }

    func removeReleasedSurfaceReferences() {
        activeSurfaces.removeAll { $0.terminalView == nil }
    }

    /// Generate and load config content into a ghostty_config_t
    func loadConfigIntoGhostty(
        _ config: ghostty_config_t,
        presentationOverrides: TerminalPresentationOverrides = .empty,
        refreshThemes: Bool = true
    ) {
        // Create temp config directory and use Ghostty themes
        let tempDir = NSTemporaryDirectory()
        let ghosttyConfigDir = (tempDir as NSString).appendingPathComponent(".config/ghostty")
        let configFilePath = (ghosttyConfigDir as NSString).appendingPathComponent("config")
        let tempThemesDir = (ghosttyConfigDir as NSString).appendingPathComponent("themes")

        do {
            let themesDirectoryExists = FileManager.default.fileExists(atPath: tempThemesDir)
            try FileManager.default.createDirectory(atPath: ghosttyConfigDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: tempThemesDir, withIntermediateDirectories: true)

            if refreshThemes || !themesDirectoryExists {
                setupThemes(tempThemesDir: tempThemesDir)
            }

            let activeThemeName = appearanceSnapshot.activeTheme.name
            let activeThemePath = (tempThemesDir as NSString).appendingPathComponent(activeThemeName)
            let theme = FileManager.default.fileExists(atPath: activeThemePath)
                ? activeThemePath
                : activeThemeName

            if theme == activeThemeName {
                Ghostty.logger.warning(
                    "Terminal theme file is unavailable at \(activeThemePath, privacy: .public)"
                )
            }

            // Detect shell for integration
            let shell = Foundation.ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
            let shellName = (shell as NSString).lastPathComponent

            // Create config with font settings, shell integration, and theme
            let effectiveFontSize = presentationOverrides.fontSize ?? configuration.fontSize
            let configContent = Ghostty.ConfigBuilder.configContent(
                fontSelection: configuration.fontSelection,
                fontSize: effectiveFontSize,
                contentPadding: configuration.contentPadding,
                shellName: shellName,
                theme: theme,
                cursorStyle: configuration.cursorStyle,
                cursorBlink: configuration.cursorBlink,
                optionAsAltMode: configuration.optionAsAltMode,
                remoteClipboardPolicy: configuration.remoteClipboardPolicy
            )

            Ghostty.logger.info("Loading Ghostty theme: \(self.appearanceSnapshot.activeTheme.name)")

            try configContent.write(toFile: configFilePath, atomically: true, encoding: String.Encoding.utf8)

            // Ghostty snapshots the process environment during ghostty_init.
            // Load this app-owned file directly so later environment changes
            // cannot hide the terminal settings or custom theme.
            Self.loadConfigFile(config, atPath: configFilePath)

            let primaryFont = configuration.fontSelection.primaryFamily
            Ghostty.logger.info("Loaded terminal settings - Font: \(primaryFont) \(Int(effectiveFontSize))pt, Theme: \(self.appearanceSnapshot.activeTheme.name)")
        } catch {
            Ghostty.logger.warning("Failed to write config: \(error)")
        }
    }

    static func loadConfigFile(_ config: ghostty_config_t, atPath path: String) {
        path.withCString { pathPointer in
            ghostty_config_load_file(config, pathPointer)
        }
    }

    /// Setup themes in temp directory - handles both structured and flattened bundle resources
    private func setupThemes(tempThemesDir: String) {
        guard let resourcePath = Bundle.main.resourcePath else { return }

        let fm = FileManager.default

        // Check if themes are in structured path (folder reference)
        let structuredThemesPath = (resourcePath as NSString).appendingPathComponent("ghostty/themes")
        if fm.fileExists(atPath: structuredThemesPath) {
            // Themes are structured - create symlink or copy
            copyThemesFromDirectory(structuredThemesPath, to: tempThemesDir)
            return
        }

        // Fallback: themes might be flattened in Resources root
        // Theme files have no extension and aren't known system files
        let knownNonThemes = Set(["Info", "Assets", "PkgInfo", "ghostty", "xterm-ghostty",
                                   "CodeSignature", "embedded", "_CodeSignature"])

        guard let files = try? fm.contentsOfDirectory(atPath: resourcePath) else { return }

        for file in files {
            let fullPath = (resourcePath as NSString).appendingPathComponent(file)
            var isDir: ObjCBool = false
            fm.fileExists(atPath: fullPath, isDirectory: &isDir)

            // Skip directories, hidden files, files with extensions, and known non-themes
            guard !isDir.boolValue else { continue }
            guard !file.hasPrefix(".") else { continue }
            guard !file.contains(".") else { continue }
            guard !knownNonThemes.contains(file) else { continue }

            // This looks like a theme file - copy to temp themes dir
            let destPath = (tempThemesDir as NSString).appendingPathComponent(file)
            if !fm.fileExists(atPath: destPath) {
                try? fm.copyItem(atPath: fullPath, toPath: destPath)
            }
        }

        copyCustomThemes(to: tempThemesDir)
        Ghostty.logger.info("Copied themes from flattened resources to \(tempThemesDir)")
    }

    /// Copy themes from a directory to temp themes dir
    private func copyThemesFromDirectory(_ sourcePath: String, to destPath: String) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: sourcePath) else { return }

        for file in files {
            guard !file.hasPrefix(".") else { continue }
            let src = (sourcePath as NSString).appendingPathComponent(file)
            let dst = (destPath as NSString).appendingPathComponent(file)

            var isDir: ObjCBool = false
            fm.fileExists(atPath: src, isDirectory: &isDir)
            guard !isDir.boolValue else { continue }

            if !fm.fileExists(atPath: dst) {
                try? fm.copyItem(atPath: src, toPath: dst)
            }
        }

        copyCustomThemes(to: destPath)
        Ghostty.logger.info("Copied themes from \(sourcePath) to \(destPath)")
    }

    private func copyCustomThemes(to tempThemesDir: String) {
        let fm = FileManager.default
        let customThemesDir = TerminalThemeStoragePaths.customThemesDirectoryPath()
        guard fm.fileExists(atPath: customThemesDir) else { return }
        guard let files = try? fm.contentsOfDirectory(atPath: customThemesDir) else { return }

        for file in files {
            guard !file.hasPrefix(".") else { continue }
            let src = (customThemesDir as NSString).appendingPathComponent(file)
            let dst = (tempThemesDir as NSString).appendingPathComponent(file)

            var isDir: ObjCBool = false
            fm.fileExists(atPath: src, isDirectory: &isDir)
            guard !isDir.boolValue else { continue }

            guard let content = try? String(contentsOfFile: src, encoding: .utf8),
                  (try? TerminalThemeValidator.validateAndNormalizeThemeContent(content)) != nil else {
                if fm.fileExists(atPath: dst) {
                    try? fm.removeItem(atPath: dst)
                }
                continue
            }

            if fm.fileExists(atPath: dst) {
                try? fm.removeItem(atPath: dst)
            }
            try? fm.copyItem(atPath: src, toPath: dst)
        }
    }
}
