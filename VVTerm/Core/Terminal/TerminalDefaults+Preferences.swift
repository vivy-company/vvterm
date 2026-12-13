import Foundation
import CoreFoundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

nonisolated enum TerminalDefaults {
    static let fontNameKey = "terminalFontName"
    static let cjkFontNameKey = "terminalCJKFontName"
    static let fontSizeKey = "terminalFontSize"
    static let cursorStyleKey = "terminalCursorStyle"
    static let cursorBlinkKey = "terminalCursorBlink"
    static let contentPaddingHorizontalKey = "terminalContentPaddingHorizontal"
    static let contentPaddingVerticalKey = "terminalContentPaddingVertical"
    static let sshAutoReconnectKey = "sshAutoReconnect"
    static let keepScreenAwakeKey = "terminalKeepScreenAwake"
    static let optionAsAltModeKey = "terminalOptionAsAltMode"
    static let preserveTerminalSizeForKeyboardKey = "terminalPreserveSizeForKeyboard"
    static let focusPaneOnHoverKey = "terminalFocusPaneOnHover"
    nonisolated static let legacyDefaultFontName = "JetBrainsMono Nerd Font"
    nonisolated static let bundledFontFamilyNames = [
        legacyDefaultFontName,
        "Hack Nerd Font",
        "FiraCode Nerd Font",
        "MesloLGS Nerd Font"
    ]
    nonisolated static let symbolFallbackFontFamily = legacyDefaultFontName
    #if os(macOS)
    nonisolated static let automaticTextFallbackFontFamilies = ["Apple SD Gothic Neo"]
    #else
    nonisolated static let automaticTextFallbackFontFamilies: [String] = []
    #endif
    nonisolated static let minimumFontSize = 4.0
    nonisolated static let maximumFontSize = 32.0
    nonisolated static let fontSizeStep = 1.0
    nonisolated static let minimumContentPadding = 0.0
    nonisolated static let maximumContentPadding = 32.0
    nonisolated static let contentPaddingStep = 1.0
    nonisolated static let defaultContentPadding = 0.0
    nonisolated static let defaultCursorStyle: TerminalCursorStyle = .block
    nonisolated static let defaultCursorBlink = true
    nonisolated static let defaultKeepScreenAwake = true
    nonisolated static let defaultFocusPaneOnHover = false
    #if os(macOS)
    nonisolated static let defaultPrimaryFontName = "Menlo"
    #endif

    @MainActor static func applyIfNeeded() {
        applyIfNeeded(defaults: .standard)
    }

    @MainActor static func applyIfNeeded(defaults: UserDefaults) {
        seedFontDefaultsIfNeeded(defaults: defaults)
        seedCursorDefaultsIfNeeded(defaults: defaults)
        sanitizeStoredContentPadding(defaults: defaults)

        if defaults.object(forKey: ImagePasteBehavior.userDefaultsKey) == nil {
            let imagePasteBehavior = RichClipboardSettings.resolvedImagePasteBehavior(defaults: defaults)
            defaults.set(imagePasteBehavior.rawValue, forKey: ImagePasteBehavior.userDefaultsKey)
        }
    }

    nonisolated static func clampedFontSize(_ fontSize: Double) -> Double {
        min(max(fontSize.rounded(), minimumFontSize), maximumFontSize)
    }

    nonisolated static func clampedContentPadding(_ padding: Double) -> Double {
        guard padding.isFinite else { return defaultContentPadding }
        return min(
            max(padding.rounded(), minimumContentPadding),
            maximumContentPadding
        )
    }

    nonisolated static func storedContentPadding(
        defaults: UserDefaults = .standard
    ) -> TerminalContentPadding {
        TerminalContentPadding(
            horizontal: storedContentPaddingValue(
                forKey: contentPaddingHorizontalKey,
                defaults: defaults
            ),
            vertical: storedContentPaddingValue(
                forKey: contentPaddingVerticalKey,
                defaults: defaults
            )
        )
    }

    @MainActor static func storedFontSize(defaults: UserDefaults = .standard) -> Double {
        let stored = defaults.object(forKey: fontSizeKey) as? Double ?? defaultFontSize
        return clampedFontSize(stored)
    }

    static func sshAutoReconnectEnabled(defaults: UserDefaults = .standard) -> Bool {
        (defaults.object(forKey: sshAutoReconnectKey) as? Bool) ?? true
    }

    static func keepScreenAwakeEnabled(defaults: UserDefaults = .standard) -> Bool {
        (defaults.object(forKey: keepScreenAwakeKey) as? Bool) ?? defaultKeepScreenAwake
    }

    static func optionAsAltMode(defaults: UserDefaults = .standard) -> TerminalOptionAsAltMode {
        guard let rawValue = defaults.string(forKey: optionAsAltModeKey) else { return .none }
        return TerminalOptionAsAltMode(rawValue: rawValue) ?? .none
    }

    @MainActor static var defaultFontSize: Double {
        #if os(macOS)
        return 12.0
        #elseif os(iOS)
        switch UIDevice.current.userInterfaceIdiom {
        case .pad:
            return 12.0
        case .phone:
            return 9.0
        default:
            return 10.0
        }
        #else
        return 10.0
        #endif
    }

    #if os(macOS)
    static var defaultFontName: String {
        defaultPrimaryFontName
    }
    #else
    static var defaultFontName: String {
        legacyDefaultFontName
    }
    #endif

    @MainActor private static func seedFontDefaultsIfNeeded(defaults: UserDefaults) {
        #if os(macOS)
        seedMacOSFontDefaultsIfNeeded(defaults: defaults)
        #else
        if let fontName = defaults.string(forKey: fontNameKey) {
            if fontName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                defaults.set(defaultFontName, forKey: fontNameKey)
            }
        } else {
            defaults.set(defaultFontName, forKey: fontNameKey)
        }

        if defaults.object(forKey: fontSizeKey) == nil {
            defaults.set(defaultFontSize, forKey: fontSizeKey)
        }
        #endif
    }

    private static func seedCursorDefaultsIfNeeded(defaults: UserDefaults) {
        if let rawStyle = defaults.string(forKey: cursorStyleKey),
           TerminalCursorStyle(rawValue: rawStyle) != nil {
            // Existing value is valid.
        } else {
            defaults.set(defaultCursorStyle.rawValue, forKey: cursorStyleKey)
        }

        if defaults.object(forKey: cursorBlinkKey) == nil {
            defaults.set(defaultCursorBlink, forKey: cursorBlinkKey)
        }
    }

    private static func sanitizeStoredContentPadding(defaults: UserDefaults) {
        for key in [contentPaddingHorizontalKey, contentPaddingVerticalKey] {
            guard let storedValue = defaults.object(forKey: key) else { continue }

            let resolvedValue = storedContentPaddingValue(forKey: key, defaults: defaults)
            guard let number = storedValue as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite,
                  number.doubleValue == resolvedValue else {
                defaults.set(resolvedValue, forKey: key)
                continue
            }
        }
    }

    private static func storedContentPaddingValue(
        forKey key: String,
        defaults: UserDefaults
    ) -> Double {
        guard let number = defaults.object(forKey: key) as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return defaultContentPadding
        }
        return clampedContentPadding(number.doubleValue)
    }

    #if os(macOS)
    @MainActor private static func seedMacOSFontDefaultsIfNeeded(defaults: UserDefaults) {
        let storedFontName = defaults.string(forKey: fontNameKey)
        let normalizedStoredFontName = storedFontName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let storedFontSize = defaults.object(forKey: fontSizeKey) as? Double

        if normalizedStoredFontName == nil || normalizedStoredFontName?.isEmpty == true {
            defaults.set(defaultPrimaryFontName, forKey: fontNameKey)
        }

        if storedFontSize == nil {
            defaults.set(defaultFontSize, forKey: fontSizeKey)
        }

        guard let resolvedFontName = defaults.string(forKey: fontNameKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !resolvedFontName.isEmpty else {
            return
        }

        let normalizedFontName = normalizedMacOSFontName(
            storedFontName: resolvedFontName,
            fontAvailability: { isAvailableMacOSFont(named: $0) }
        )

        if normalizedFontName != resolvedFontName {
            defaults.set(normalizedFontName, forKey: fontNameKey)
        }
    }

    static func normalizedMacOSFontName(
        storedFontName: String,
        fontAvailability: (String) -> Bool
    ) -> String {
        fontAvailability(storedFontName) ? storedFontName : defaultPrimaryFontName
    }

    @MainActor private static func isAvailableMacOSFont(named fontName: String) -> Bool {
        NSFont(name: fontName, size: 12) != nil
    }
    #endif
}
