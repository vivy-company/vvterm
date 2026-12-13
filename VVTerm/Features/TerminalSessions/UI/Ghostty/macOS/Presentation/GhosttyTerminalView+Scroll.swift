#if os(macOS)
import AppKit
import Combine

// MARK: - GhosttyTerminalView Extension

extension GhosttyTerminalView {
    /// Notify the terminal of a size change (used by scroll view wrapper)
    func sizeDidChange(_ size: CGSize) {
        guard let surface = surface?.unsafeCValue else { return }
        let scaledSize = convertToBacking(size)
        guard let surfaceSize = TerminalGeometryConversion.ghosttySurfaceSize(
            width: scaledSize.width,
            height: scaledSize.height
        ) else {
            return
        }
        ghostty_surface_set_size(surface, surfaceSize.width, surfaceSize.height)

        // Trigger a refresh to process the size change
        ghostty_surface_refresh(surface)

        // Force layout to update and notify resize callback
        needsLayout = true
    }
}
#endif
