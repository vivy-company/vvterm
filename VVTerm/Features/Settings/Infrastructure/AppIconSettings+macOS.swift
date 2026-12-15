#if os(macOS)
import AppKit

extension AppIconSettings {
    static func live(defaults: UserDefaults = .standard) -> AppIconSettings {
        let key = "appearance.dockIcon"
        return AppIconSettings(
            current: { defaults.string(forKey: key).flatMap(AppIcon.init(rawValue:)) ?? .defaultIcon },
            isSupported: { true },
            apply: { icon in
                NSApp.applicationIconImage = try icon.dockImage()
                if icon == .defaultIcon {
                    defaults.removeObject(forKey: key)
                } else {
                    defaults.set(icon.rawValue, forKey: key)
                }
            }
        )
    }

    func restoreDockIcon() {
        guard selected != .defaultIcon else { return }
        NSApp.applicationIconImage = try? selected.dockImage()
    }
}

extension AppIcon {
    func dockImage() throws -> NSImage? {
        guard self != .defaultIcon else { return nil }
        guard let tile = NSImage(named: previewName) else { throw CocoaError(.fileNoSuchFile) }
        // Icon Composer exports fill the canvas. Leave the standard Mac Dock margin.
        return NSImage(size: NSSize(width: 512, height: 512), flipped: false) { rect in
            tile.draw(in: rect.insetBy(dx: 51, dy: 51))
            return true
        }
    }
}
#endif
