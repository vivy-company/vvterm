//
//  TerminalDefaults.swift
//  VVTerm
//

import Foundation
import CoreFoundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

nonisolated enum TerminalCursorStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case block
    case bar
    case underline
    case blockHollow = "block_hollow"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .block: return String(localized: "Block")
        case .bar: return String(localized: "Bar")
        case .underline: return String(localized: "Underline")
        case .blockHollow: return String(localized: "Block Hollow")
        }
    }
}

nonisolated enum TerminalZoomAction: Equatable, Sendable {
    case zoomIn
    case zoomOut
    case reset
}

nonisolated enum TerminalZoomShortcutKey: Sendable {
    case equal
    case literalPlus
    case minus
    case zero
    case keypadPlus
    case keypadMinus
    case keypadZero
}

nonisolated enum TerminalZoomShortcutRouting {
    nonisolated static func key(forCommandInput input: String) -> TerminalZoomShortcutKey? {
        switch input {
        case "=": .equal
        case "+": .literalPlus
        case "-": .minus
        case "0": .zero
        default: nil
        }
    }

    nonisolated static func resolvedKey(
        physicalKey: TerminalZoomShortcutKey?,
        characters: String
    ) -> TerminalZoomShortcutKey? {
        if characters == "+" {
            return .literalPlus
        }
        return physicalKey
    }

    nonisolated static func action(
        for key: TerminalZoomShortcutKey,
        hasCommandModifier: Bool,
        hasShiftModifier: Bool,
        hasControlModifier: Bool,
        hasAlternateModifier: Bool
    ) -> TerminalZoomAction? {
        guard hasCommandModifier,
              !hasControlModifier,
              !hasAlternateModifier else {
            return nil
        }

        switch key {
        case .equal:
            return .zoomIn
        case .literalPlus, .keypadPlus:
            return .zoomIn
        case .minus, .keypadMinus:
            return hasShiftModifier ? nil : .zoomOut
        case .zero, .keypadZero:
            return hasShiftModifier ? nil : .reset
        }
    }
}

nonisolated enum TerminalOptionAsAltMode: String, CaseIterable, Identifiable, Sendable {
    case none
    case left
    case right
    case both

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return String(localized: "Neither Option Key")
        case .left: return String(localized: "Left Option Key")
        case .right: return String(localized: "Right Option Key")
        case .both: return String(localized: "Both Option Keys")
        }
    }

    func usesOptionKeyAsAlt(_ side: TerminalOptionKeySide) -> Bool {
        switch (self, side) {
        case (.none, _): false
        case (.left, .left), (.right, .right), (.both, _): true
        default: false
        }
    }
}

nonisolated enum TerminalOptionKeySide: Sendable {
    case left
    case right
}

nonisolated struct TerminalZoomResult: Hashable, Sendable {
    let presentationOverrides: TerminalPresentationOverrides
    let effectiveFontSize: Double
}

nonisolated struct TerminalPresentationOverrides: Codable, Hashable, Sendable {
    nonisolated static let empty = TerminalPresentationOverrides()

    var fontSize: Double?

    init(fontSize: Double? = nil) {
        self.fontSize = fontSize.map(TerminalDefaults.clampedFontSize)
    }

    var isEmpty: Bool {
        fontSize == nil
    }

    @MainActor func resolvedFontSize(defaults: UserDefaults = .standard) -> Double {
        fontSize ?? TerminalDefaults.storedFontSize(defaults: defaults)
    }

    @MainActor func applyingZoom(
        _ action: TerminalZoomAction,
        defaults: UserDefaults = .standard
    ) -> TerminalPresentationOverrides {
        var overrides = self
        let currentFontSize = resolvedFontSize(defaults: defaults)

        switch action {
        case .zoomIn:
            overrides.fontSize = TerminalDefaults.clampedFontSize(currentFontSize + TerminalDefaults.fontSizeStep)
        case .zoomOut:
            overrides.fontSize = TerminalDefaults.clampedFontSize(currentFontSize - TerminalDefaults.fontSizeStep)
        case .reset:
            overrides.fontSize = nil
        }

        return overrides
    }
}

nonisolated enum TerminalZoomPresentation {
    static let pinchZoomInThreshold = 1.12
    static let pinchZoomOutThreshold = 0.89
    static let magnificationStepThreshold = 0.12
    static let indicatorFadeInDuration = 0.12
    static let indicatorFadeOutDuration = 0.18
    static let indicatorHideDelay = 0.8
    static let indicatorGestureEndHideDelay = 0.45
    static let indicatorMinimumWidth = 112.0
    static let indicatorMinimumHeight = 72.0

    static var indicatorTitle: String {
        String(localized: "Font Size")
    }

    static func formattedFontSize(_ fontSize: Double) -> String {
        String(format: "%.0f pt", fontSize)
    }
}
