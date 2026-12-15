#if os(iOS)
import UIKit

extension AppIconSettings {
    static func live() -> AppIconSettings {
        AppIconSettings(
            current: {
                let name = UIApplication.shared.alternateIconName
                return AppIcon.allCases.first { $0.alternateName == name } ?? .defaultIcon
            },
            isSupported: { UIApplication.shared.supportsAlternateIcons },
            apply: { try await UIApplication.shared.setAlternateIconName($0.alternateName) }
        )
    }
}
#endif
