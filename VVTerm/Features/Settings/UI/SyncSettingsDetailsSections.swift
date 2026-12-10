import SwiftUI

struct SyncSettingsDetailsSections: View {
    let summary: SyncSettingsContentSummary
    let contentSyncState: SyncSettingsContentSyncState
    let syncEnabled: Bool
    let lastSuccessfulSyncDate: Date?
    let pendingChangeCount: Int
    let lastError: SyncSettingsErrorRecord?
    let diagnostics: String
    let requestCredentialRemoval: () -> Void

    @State private var copiedDiagnostics: String?

    var body: some View {
        syncedDataSection
        syncDetailsSection
        if !syncEnabled {
            credentialRemovalSection
        }
    }

    private var syncedDataSection: some View {
        Section {
            SettingsContentRow(
                title: "Servers",
                icon: .servers,
                value: Text(summary.serverCount, format: .number)
            )
            .accessibilityIdentifier("vvterm.settings.sync.details.servers")
            SettingsContentRow(
                title: "Workspaces",
                icon: .workspaces,
                value: Text(summary.workspaceCount, format: .number)
            )
            .accessibilityIdentifier("vvterm.settings.sync.details.workspaces")
            SettingsContentRow(
                title: "Server Credentials",
                icon: .credentials,
                value: Text(summary.serverCredentialCount, format: .number)
            )
            .accessibilityIdentifier("vvterm.settings.sync.details.serverCredentials")
            SettingsContentRow(
                title: "Reusable SSH Keys",
                icon: .sshKeys,
                value: Text(summary.reusableSSHKeyCount, format: .number)
            )
            .accessibilityIdentifier("vvterm.settings.sync.details.reusableSSHKeys")
            SettingsContentRow(
                title: "Custom Themes",
                icon: .themes,
                value: Text(summary.customThemeCount, format: .number)
            )
            .accessibilityIdentifier("vvterm.settings.sync.details.customThemes")
            SettingsContentRow(
                title: "Custom Fonts",
                icon: .fonts,
                value: Text(summary.customFontCount, format: .number)
            )
            .accessibilityIdentifier("vvterm.settings.sync.details.customFonts")
            SettingsContentRow(title: "Terminal Appearance", icon: .terminalAppearance, value: storageStatus)
            SettingsContentRow(title: "Keyboard Toolbar", icon: .keyboard, value: storageStatus)
            SettingsContentRow(title: "Stats Layout", icon: .stats, value: storageStatus)
            SettingsContentRow(title: "Cloudflare Tokens", icon: .cloudflareTokens, value: storageStatus)
        } header: {
            Text(contentSyncState.sectionTitle)
        } footer: {
            if syncEnabled {
                Text("Passwords, private keys, passphrases, and Cloudflare tokens use iCloud Keychain.")
            }
        }
    }

    private var syncDetailsSection: some View {
        Section("Sync Details") {
            if let lastSuccessfulSyncDate {
                LabeledContent("Last Successful Sync") {
                    Text(
                        lastSuccessfulSyncDate,
                        format: .dateTime.year().month().day().hour().minute()
                    )
                    .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("vvterm.settings.sync.details.lastSuccessful")
            }

            if pendingChangeCount > 0 {
                LabeledContent("Pending Changes") {
                    Text(pendingChangeCount, format: .number)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("vvterm.settings.sync.details.pendingChanges")
            }

            if let lastError {
                LabeledContent("Last Sync Error") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(lastError.category.title)
                        Text(
                            lastError.date,
                            format: .dateTime.year().month().day().hour().minute()
                        )
                        .font(.caption)
                    }
                    .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("vvterm.settings.sync.details.lastError")
            }

            Button {
                Clipboard.copy(diagnostics)
                copiedDiagnostics = diagnostics
                SyncSettingsAccessibilityAnnouncement.post(
                    String(localized: "Copied")
                )
            } label: {
                Text(
                    copiedDiagnostics == diagnostics
                        ? String(localized: "Copied")
                        : String(localized: "Copy Diagnostics")
                )
            }
            .accessibilityIdentifier("vvterm.settings.sync.copyDiagnostics")
        }
    }

    private var credentialRemovalSection: some View {
        Section {
            Button(role: .destructive, action: requestCredentialRemoval) {
                Label("Remove Credentials from iCloud Keychain", systemImage: "key.slash")
            }
            .accessibilityIdentifier("vvterm.settings.sync.removeCredentials")
        } footer: {
            Text("Credentials remain on this device. Existing app data in iCloud is not deleted.")
        }
    }

    private var storageStatus: Text {
        Text(contentSyncState.rowTitle)
    }
}
