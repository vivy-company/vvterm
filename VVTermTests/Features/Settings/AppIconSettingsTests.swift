import Foundation
import Testing
@testable import VVTerm
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor
struct AppIconSettingsTests {
    @Test func catalogHasOneDefaultAndNoDuplicates() {
        let icons = AppIcon.Collection.allCases.flatMap(\.icons)
        #expect(icons == AppIcon.allCases)
        #expect(AppIcon.Collection.allCases == [.vvterm, .cats, .night, .keys])
        #expect(AppIcon.Collection.vvterm.icons == [.draft, .classic, .gate, .form, .blueprint])
        #expect(AppIcon.Collection.night.icons == [.phase, .rain, .echo])
        #expect(icons.count == 18)
        #expect(icons.filter { $0.alternateName == nil } == [.draft])
        #expect(AppIcon.classic.alternateName == "AppIcon")
        #expect(Set(icons.compactMap(\.alternateName)).count == icons.count - 1)
    }

    @Test func bundledArtworkMatchesCatalog() throws {
        #if os(iOS)
        let expected = Set(AppIcon.allCases.compactMap(\.alternateName))
        // Bundle.infoDictionary resolves device-specific keys for the current device.
        let data = try Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        let info = try #require(plist as? [String: Any])
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            let icons = try #require(info[key] as? [String: Any])
            let primary = try #require(icons["CFBundlePrimaryIcon"] as? [String: Any])
            #expect(primary["CFBundleIconName"] as? String == "VVIconDraft")
            let alternatives = try #require(icons["CFBundleAlternateIcons"] as? [String: Any])
            #expect(Set(alternatives.keys) == expected)
        }
        #elseif os(macOS)
        #expect(Bundle.main.infoDictionary?["CFBundleIconName"] as? String == "VVIconDraft")
        #endif
        for icon in AppIcon.allCases {
            #if os(iOS)
            #expect(UIImage(named: icon.previewName) != nil)
            #expect(UIImage(named: icon.previewName + "Tinted") != nil)
            #else
            #expect(NSImage(named: icon.previewName) != nil)
            #expect(NSImage(named: icon.previewName + "Tinted") != nil)
            #expect(try (icon.dockImage() == nil) == (icon == .draft))
            #endif
        }
    }

    @Test(arguments: AppIcon.allCases)
    func onlyVVTermIconsAreFree(_ icon: AppIcon) async throws {
        let freeIcons: Set<AppIcon> = [.draft, .classic, .gate, .form, .blueprint]
        let initial: AppIcon = icon == .draft ? .classic : .draft
        var current = initial
        let settings = AppIconSettings(current: { current }, isSupported: { true }) { current = $0 }

        if freeIcons.contains(icon) {
            try await settings.select(icon, access: .free)
        } else {
            try await settings.select(icon, access: .checking)
            #expect(current == initial)
            await #expect(throws: AppIconSettings.SelectionError.proRequired) {
                try await settings.select(icon, access: .free)
            }
            #expect(current == initial)
            #expect(settings.pending == nil)
            try await settings.select(icon, access: .pro)
        }
        #expect(settings.selected == icon)
    }

    @Test func changeAndResetSkipRedundantRequests() async throws {
        var current = AppIcon.draft
        var applied: [AppIcon] = []
        let settings = AppIconSettings(current: { current }, isSupported: { true }) { icon in
            current = icon
            applied.append(icon)
        }
        try await settings.select(.classic, access: .free)
        #expect(settings.selected == .classic)
        try await settings.select(.classic, access: .free)
        try await settings.select(.draft, access: .free)
        #expect(applied == [.classic, .draft])
        #expect(settings.selected == .draft)
        #expect(settings.pending == nil)
    }

    @Test func readsSystemIconOnlyOnFirstUseAndAfterChange() async throws {
        var reads = 0
        weak var observer: AppIconSettings?
        let settings = AppIconSettings(current: {
            reads += 1
            return .classic
        }, isSupported: { true }) { icon in
            #expect(observer?.pending == icon)
            #expect(observer?.selected == .classic)
            #expect(reads == 1)
        }
        observer = settings
        #expect(reads == 0)
        #expect(settings.selected == .classic)
        try await settings.select(.ice, access: .pro)
        #expect(reads == 2)
        #expect(settings.selected == .classic)
    }

    @Test func failedChangeKeepsSystemChoice() async {
        let settings = AppIconSettings(current: { .form }, isSupported: { true }) { _ in
            throw CocoaError(.fileNoSuchFile)
        }
        await #expect(throws: CocoaError.self) { try await settings.select(.mew, access: .pro) }
        #expect(settings.selected == .form)
        #expect(settings.pending == nil)
    }

    @Test func unsupportedDeviceDoesNotRequestAChange() async throws {
        let settings = AppIconSettings(current: { .classic }, isSupported: { false }) { _ in
            Issue.record("Requested an unsupported icon change")
        }
        try await settings.select(.home, access: .pro)
        #expect(settings.selected == .classic)
    }

    #if os(macOS)
    @Test func dockChoiceSurvivesRelaunchAndResetsToDraft() async throws {
        let suite = "AppIconSettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let original = NSApp.applicationIconImage
        defer {
            NSApp.applicationIconImage = original
            defaults.removePersistentDomain(forName: suite)
        }

        let settings = AppIconSettings.live(defaults: defaults)
        #expect(settings.selected == .draft)
        try await settings.select(.classic, access: .free)
        let restored = AppIconSettings.live(defaults: defaults)
        #expect(restored.selected == .classic)
        NSApp.applicationIconImage = nil
        restored.restoreDockIcon()
        #expect(NSApp.applicationIconImage?.size == NSSize(width: 512, height: 512))
        try await restored.select(.draft, access: .free)
        #expect(AppIconSettings.live(defaults: defaults).selected == .draft)
    }
    #endif
}
