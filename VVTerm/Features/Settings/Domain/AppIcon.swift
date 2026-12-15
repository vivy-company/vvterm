enum AppIcon: String, CaseIterable {
    case draft = "Draft"
    case classic = "Classic"
    case gate = "Gate"
    case form = "Form"
    case blueprint = "Blueprint"
    case mew = "Mew"
    case mochi = "Mochi"
    case nap = "Nap"
    case type = "Type"
    case home = "Home"
    case phase = "Phase"
    case rain = "Rain"
    case echo = "Echo"
    case duo = "Duo"
    case ice = "Ice"
    case violet = "Violet"
    case pearl = "Pearl"
    case glacier = "Glacier"

    static let defaultIcon = AppIcon.draft

    enum Collection: CaseIterable {
        case vvterm, cats, night, keys

        var requiresPro: Bool { self != .vvterm }

        var icons: [AppIcon] {
            AppIcon.allCases.filter { $0.collection == self }
        }
    }

    var collection: Collection {
        switch self {
        case .draft, .classic, .gate, .form, .blueprint: .vvterm
        case .mew, .mochi, .nap, .type, .home: .cats
        case .phase, .rain, .echo: .night
        case .duo, .ice, .violet, .pearl, .glacier: .keys
        }
    }

    var alternateName: String? {
        guard self != .defaultIcon else { return nil }
        return self == .classic ? "AppIcon" : "VVIcon" + rawValue
    }

    var previewName: String {
        "PreviewVVIcon" + rawValue
    }
}
