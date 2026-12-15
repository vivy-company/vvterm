import SwiftUI

struct SettingsContentRow: View {
    enum Icon: String {
        case servers = "server.rack"
        case workspaces = "folder"
        case connections = "rectangle.stack"
        case fileTabs = "doc.on.doc"
        case customActions = "command"
        case appIcons = "app"
        case radialControl = "circle.grid.2x2"
        case fonts = "textformat"
        case splitPanes = "rectangle.split.2x1"
        case docker = "shippingbox"
        case cjkFont = "character.book.closed"
        case environments = "paintbrush"
        case credentials = "key.fill"
        case sshKeys = "key.horizontal.fill"
        case themes = "paintpalette"
        case terminalAppearance = "circle.lefthalf.filled"
        case keyboard = "keyboard"
        case stats = "chart.xyaxis.line"
        case cloudflareTokens = "lock.shield"

        var color: Color {
            switch self {
            case .servers, .connections: .indigo
            case .workspaces, .fileTabs, .appIcons: .blue
            case .customActions, .radialControl, .themes: .purple
            case .fonts, .cjkFont: .pink
            case .splitPanes, .stats: .teal
            case .docker, .cloudflareTokens: .orange
            case .environments: .green
            case .credentials, .sshKeys: .brown
            case .terminalAppearance: .primary
            case .keyboard: .settingsKeyboard
            }
        }
    }

    let title: LocalizedStringResource
    let icon: Icon
    let value: Text

    var body: some View {
        LabeledContent {
            value.foregroundStyle(.secondary)
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: icon.rawValue)
                    #if os(iOS)
                    .foregroundStyle(icon.color)
                    #endif
                    .accessibilityHidden(true)
            }
        }
    }
}
