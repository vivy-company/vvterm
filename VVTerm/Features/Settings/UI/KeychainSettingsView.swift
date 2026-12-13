import SwiftUI
import UniformTypeIdentifiers

enum SSHKeySettingsFailurePresentation {
    static func message(
        for operation: SSHKeySettingsCoordinator.Operation,
        failure: SSHKeySettingsFailure
    ) -> String {
        let format = switch operation {
        case .importKey:
            String(localized: "Failed to save key: %@")
        case .generateKey:
            String(localized: "Failed to generate key: %@")
        case .deleteKey:
            String(localized: "Failed to delete key: %@")
        }
        return String(format: format, details(for: failure))
    }

    static func details(for failure: SSHKeySettingsFailure) -> String {
        switch failure {
        case .keychain(let status):
            "Keychain error: \(status)"
        case .keychainEncodingFailed:
            "Failed to encode data for Keychain"
        case .keychainDecodingFailed:
            "Failed to decode data from Keychain"
        case .keychainItemNotFound:
            "Item not found in Keychain"
        case .credentialServerMismatch:
            "Credentials do not belong to this server"
        case .keychainCopyVerificationFailed:
            "VVTerm could not verify the copied Keychain item"
        case .keyGenerationFailed:
            String(localized: "Failed to generate SSH key")
        case .keyEncodingFailed:
            String(localized: "Failed to encode key data")
        case .rsaExportFailed:
            String(localized: "Failed to export RSA key")
        case .invalidKeyData:
            String(localized: "Invalid key data")
        case .unavailable:
            String(localized: "The SSH key operation could not be completed.")
        }
    }
}

// MARK: - Keychain Settings View

struct KeychainSettingsView: View {
    @EnvironmentObject var coordinator: SSHKeySettingsCoordinator
    @State private var showingAddKey = false
    @State private var showingGenerateKey = false
    @State private var keyToDelete: SSHKeyEntry?
    @State var keyToShowDetails: SSHKeyEntry?

    var body: some View {
        Group {
            if coordinator.keys.isEmpty {
                emptyKeysView
            } else {
                Form {
                    Section {
                        ForEach(coordinator.keys) { key in
                            platformKeyRow(for: key)
                        }
                    } footer: {
                        Text("Keys are stored securely in your device's Keychain. Passphrases are stored separately.")
                    }

                    if let deleteError {
                        Section {
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text(deleteError)
                                    .font(.caption)
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        showingGenerateKey = true
                    } label: {
                        Label("Generate New Key", systemImage: "wand.and.stars")
                    }
                    Button {
                        showingAddKey = true
                    } label: {
                        Label("Import Key", systemImage: "square.and.arrow.down")
                    }
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .adaptiveSoftScrollEdges()
        .onAppear {
            coordinator.clearFailure(for: .deleteKey)
            coordinator.loadKeys()
        }
        .sheet(isPresented: $showingAddKey) {
            AddSSHKeySheet(onSave: { _ in })
                .adaptiveSoftScrollEdges()
        }
        .sheet(isPresented: $showingGenerateKey) {
            GenerateSSHKeySheet(onSave: { entry in
                keyToShowDetails = entry
            })
            .adaptiveSoftScrollEdges()
        }
        .sheet(item: $keyToShowDetails) { key in
            KeyDetailsSheet(keyEntry: key)
                .adaptiveSoftScrollEdges()
        }
        .alert(
            "Delete SSH Key",
            isPresented: Binding(
                get: { keyToDelete != nil },
                set: { if !$0 { keyToDelete = nil } }
            ),
            presenting: keyToDelete
        ) { key in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                coordinator.deleteKey(key)
            }
        } message: { key in
            Text(String(format: String(localized: "Are you sure you want to delete '%@'? This cannot be undone."), key.name))
        }
    }

    @ViewBuilder
    private var emptyKeysView: some View {
        let generateButton = Button {
            showingGenerateKey = true
        } label: {
            Label("Generate New Key", systemImage: "wand.and.stars")
                .labelStyle(.titleAndIcon)
                .font(.body.weight(.medium))
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(.tint, in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)

        let importButton = Button {
            showingAddKey = true
        } label: {
            Label("Import Key", systemImage: "square.and.arrow.down")
                .labelStyle(.titleAndIcon)
                .font(.body.weight(.medium))
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(.tint)
        }
        .buttonStyle(.plain)

        let actions = ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                generateButton
                importButton
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(spacing: 12) {
                generateButton
                importButton
            }
        }

        if #available(iOS 17.0, macOS 14.0, *) {
            ContentUnavailableView {
                Label("No Keys Stored", systemImage: "key")
            } description: {
                Text("Add keys to quickly use them when creating new servers")
            } actions: {
                actions
            }
        } else {
            VStack(spacing: 12) {
                Label("No Keys Stored", systemImage: "key")
                    .font(.headline)
                Text("Add keys to quickly use them when creating new servers")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                actions
            }
            .padding()
        }
    }

    private var deleteError: String? {
        guard let failure = coordinator.failure(for: .deleteKey) else {
            return nil
        }
        return SSHKeySettingsFailurePresentation.message(
            for: .deleteKey,
            failure: failure
        )
    }

    private func copyToClipboard(_ text: String) {
        Clipboard.copy(text)
    }

    @ViewBuilder
    func keyActions(for key: SSHKeyEntry) -> some View {
        Button {
            keyToShowDetails = key
        } label: {
            Label(String(localized: "Details"), systemImage: "info.circle")
        }
        .tint(.gray)

        Button {
            if let publicKey = key.publicKey {
                copyToClipboard(publicKey)
            }
        } label: {
            Label(String(localized: "Copy to Clipboard"), systemImage: "doc.on.doc")
        }
        .tint(.blue)
        .disabled(key.publicKey == nil)

        Button(role: .destructive) {
            keyToDelete = key
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }
}

// MARK: - SSH Key Row

struct SSHKeyRow: View {
    let key: SSHKeyEntry

    var body: some View {
        HStack(spacing: 12) {
            SettingsNavigationIcon(systemImage: keyIcon, color: .brown)
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(key.name)
                    .font(.body)
                    .fontWeight(.medium)

                HStack(spacing: 8) {
                    if let algorithm = key.algorithmLabel {
                        Text(algorithm)
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary)
                            .clipShape(Capsule())
                    }
                    if key.hasPassphrase {
                        Label("Protected", systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    let relative = key.createdAt.formatted(.relative(presentation: .named))
                    Text(String(format: String(localized: "Added %@"), relative))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()
        }
        .padding(.vertical, 4)
    }

    private var keyIcon: String {
        if let keyType = key.keyType {
            switch keyType {
            case .composite: return "lock.shield.fill"
            case .ed25519: return "cpu"
            case .rsa4096: return "lock.doc.fill"
            }
        }
        return key.hasPassphrase ? "lock.shield.fill" : "key.fill"
    }
}
