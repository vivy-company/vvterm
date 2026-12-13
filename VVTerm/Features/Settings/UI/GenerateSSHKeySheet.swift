import SwiftUI
import UniformTypeIdentifiers

// MARK: - Generate SSH Key Sheet

struct GenerateSSHKeySheet: View {
    let onSave: (SSHKeyEntry) -> Void

    @Environment(\.dismiss) var dismiss
    @EnvironmentObject private var coordinator: SSHKeySettingsCoordinator

    @State private var name: String = ""
    @State private var keyType: SSHKeyType = .composite
    @State private var passphrase: String = ""
    @State private var confirmPassphrase: String = ""
    @State private var isGenerating = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Key Name") {
                    TextField("e.g., Personal MacBook, Work Key", text: $name)
                }

                Section {
                    Picker("Algorithm", selection: $keyType) {
                        ForEach(SSHKeyType.allCases) { type in
                            Text(type.displayName).tag(type)
                        }
                    }
                    .pickerStyle(.menu)
                } header: {
                    Text("Key Type")
                } footer: {
                    Text(keyType.description)
                }

                Section {
                    SecureField("Passphrase", text: $passphrase)
                    if !passphrase.isEmpty {
                        SecureField("Confirm passphrase", text: $confirmPassphrase)
                    }
                } header: {
                    Text("Passphrase (Optional)")
                } footer: {
                    Text("Protect your key with a passphrase. Leave empty for no protection.")
                }

                if let generationError {
                    Section {
                        Text(generationError)
                            .foregroundStyle(.red)
                    }
                }

            }
            .formStyle(.grouped)
            .navigationTitle("Generate SSH Key")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    #if os(iOS)
                    if #available(iOS 26, *) {
                        Button(role: .cancel) { dismiss() }
                    } else {
                        Button("Cancel") { dismiss() }
                    }
                    #else
                    Button("Cancel") { dismiss() }
                    #endif
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: confirmationRole, action: { isGenerating = true }) {
                        #if os(iOS)
                        Label("Generate", systemImage: "checkmark")
                            .labelStyle(.iconOnly)
                        #else
                        Text("Generate")
                        #endif
                    }
                    #if os(iOS)
                    .tint(.blue)
                    #endif
                    .disabled(!isValidForGeneration || isGenerating)
                }
            }
        }
        .adaptiveSoftScrollEdges()
        .overlay { if isGenerating { ProgressView() } }
        .disabled(isGenerating)
        .task(id: isGenerating) {
            if isGenerating { await generateKey() }
        }
        .onAppear {
            coordinator.clearFailure(for: .generateKey)
        }
    }

    private var confirmationRole: ButtonRole? {
        #if os(iOS)
        if #available(iOS 26, *) { return .confirm }
        #endif
        return nil
    }

    private var isValidForGeneration: Bool {
        !name.isEmpty && (passphrase.isEmpty || passphrase == confirmPassphrase)
    }

    private func generateKey() async {
        defer { isGenerating = false }
        if let entry = await coordinator.generateAndStoreKey(
            name: name,
            passphrase: passphrase.isEmpty ? nil : passphrase,
            keyType: keyType
        ) {
            onSave(entry)
            dismiss()
        }
    }

    private var generationError: String? {
        guard let failure = coordinator.failure(for: .generateKey) else {
            return nil
        }
        return SSHKeySettingsFailurePresentation.message(
            for: .generateKey,
            failure: failure
        )
    }
}

// MARK: - Key Details Sheet

struct KeyDetailsSheet: View {
    let keyEntry: SSHKeyEntry

    @Environment(\.dismiss) var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(String(localized: "Key Name"), value: keyEntry.name)
                    if let algorithm = keyEntry.algorithmLabel {
                        LabeledContent(String(localized: "Key Type"), value: algorithm)
                    }
                    LabeledContent(String(localized: "Added")) {
                        Text(keyEntry.createdAt, style: .date)
                    }
                    LabeledContent(String(localized: "Passphrase")) {
                        Text(keyEntry.hasPassphrase ? String(localized: "Protected") : "-")
                    }
                }

                Section {
                    if let publicKey = keyEntry.publicKey {
                        Text(publicKey)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        HStack {
                            Button {
                                copyToClipboard(publicKey)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                    Text(copied ? String(localized: "Copied") : String(localized: "Copy to Clipboard"))
                                }
                            }
                            .buttonStyle(.borderedProminent)

                            Spacer()
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(localized: "No Public Key"))
                                .foregroundStyle(.secondary)
                            Text(String(localized: "This key was imported without a public key."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text(String(localized: "Public Key"))
                } footer: {
                    Text(String(localized: "Add this to your server's ~/.ssh/authorized_keys file:"))
                }
            }
            .formStyle(.grouped)
            .navigationTitle(String(localized: "SSH Key"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .cancellationAction) {
                    if #available(iOS 26, *) {
                        Button(role: .cancel) { dismiss() }
                    } else {
                        Button("Done") { dismiss() }
                    }
                }
                #else
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                #endif
            }
        }
        .adaptiveSoftScrollEdges()
    }

    private func copyToClipboard(_ text: String) {
        Clipboard.copy(text)
        copied = true
    }
}

// MARK: - Public Key Display Sheet (for newly generated keys)

struct PublicKeyDisplaySheet: View {
    let publicKey: String
    let fingerprint: String

    @Environment(\.dismiss) var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Fingerprint")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(fingerprint)
                        .font(.system(.caption, design: .monospaced))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)

                Text("Add this to your server's ~/.ssh/authorized_keys file:")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                ScrollView {
                    Text(publicKey)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .padding(.horizontal)

                Button {
                    copyToClipboard(publicKey)
                } label: {
                    Label(
                        copied ? String(localized: "Copied") : String(localized: "Copy to Clipboard"),
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.vertical)
            .navigationTitle("Public Key")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .cancellationAction) {
                    SheetDismissButton(title: "Done") { dismiss() }
                }
                #else
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                #endif
            }
        }
        .adaptiveSoftScrollEdges()
    }

    private func copyToClipboard(_ text: String) {
        Clipboard.copy(text)
        copied = true
    }
}

// MARK: - Preview

#if DEBUG
    #Preview {
        KeychainSettingsView()
            .environmentObject(SSHKeySettingsCoordinator.preview)
    }
#endif
