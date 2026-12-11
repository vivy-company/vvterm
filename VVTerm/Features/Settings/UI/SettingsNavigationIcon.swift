import SwiftUI

struct SettingsNavigationIcon: View {
    let systemImage: String
    let color: Color

    var body: some View {
        #if os(macOS)
        let size: CGFloat = 20
        #else
        let size: CGFloat = 28
        #endif
        let tile = RoundedRectangle(cornerRadius: size / 4, style: .continuous)
        Image(systemName: systemImage)
            .resizable()
            .scaledToFit()
            .fontWeight(.medium)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(.white)
            .padding(size * 5 / 28)
            .frame(width: size, height: size)
            .background {
                tile.fill(color)
                tile.fill(.linearGradient(
                    colors: [.white.opacity(0.05), .black.opacity(0.04)],
                    startPoint: .top,
                    endPoint: .bottom
                ))
                tile.strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}

extension SettingsRoute {
    @MainActor
    var navigationIcon: SettingsNavigationIcon {
        switch self {
        case .pro: .init(systemImage: "sparkles", color: .orange)
        case .appearanceAndLanguage: .init(systemImage: "paintbrush", color: .purple)
        case .navigationAndStats: .init(systemImage: "sidebar.left", color: .indigo)
        case .privacyAndAppLock: .init(systemImage: "lock.shield", color: .red)
        case .terminalAppearance: .init(systemImage: "textformat", color: .black)
        case .keyboardAndInput: .init(systemImage: "keyboard", color: .settingsKeyboard)
        case .sessionsAndConnections: .init(systemImage: "arrow.triangle.2.circlepath", color: .cyan)
        case .clipboardAndPaste: .init(systemImage: "doc.on.clipboard", color: .teal)
        case .sshKeys: .init(systemImage: "key", color: .brown)
        case .trustedHosts: .init(systemImage: "checkmark.shield", color: .green)
        case .iCloudSync: .init(systemImage: "icloud", color: .blue)
        case .transcription: .init(systemImage: "waveform", color: .pink)
        case .aboutAndSupport: .init(systemImage: "info.circle", color: .gray)
        }
    }
}

extension Color {
    static let settingsKeyboard = Color(red: 0.34, green: 0.43, blue: 0.53)
}
