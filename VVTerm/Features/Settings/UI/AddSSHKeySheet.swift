import SwiftUI
import UniformTypeIdentifiers

// MARK: - Add SSH Key Sheet

struct AddSSHKeySheet: View {
    let onSave: (SSHKeyEntry) -> Void

    @Environment(\.dismiss) var dismiss
    @EnvironmentObject private var coordinator: SSHKeySettingsCoordinator

    @State private var name: String = ""
    @State private var keyContent = Data()
    @State private var passphrase: String = ""
    @State private var showingKeyImporter = false
    @State private var isSaving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Key Name") {
                    TextField("e.g., Personal MacBook, Work Key", text: $name)
                }

                Section("Private Key") {
                    Menu {
                        Button("Import Key File") {
                            showingKeyImporter = true
                        }

                        Button("Paste") {
                            pasteKeyFromClipboard()
                        }
                    } label: {
                        Label(keyContent.isEmpty ? "Add Private Key" : "Replace Private Key", systemImage: "key.fill")
                    }

                    if !keyContent.isEmpty {
                        LabeledContent("Key Type", value: SSHKeyGenerator.algorithmHint(keyContent) ?? String(localized: "Automatic"))
                    }
                }

                Section {
                    SecureField("Key passphrase", text: $passphrase)
                } header: {
                    Text("Passphrase (Optional)")
                } footer: {
                    Text("If your key is encrypted with a passphrase, enter it here. Leave empty for keys without passphrase.")
                }

                if let presentedError {
                    Section {
                        Text(presentedError)
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add SSH Key")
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
                    Button(role: confirmationRole, action: { isSaving = true }) {
                        #if os(iOS)
                        Label("Save", systemImage: "checkmark")
                            .labelStyle(.iconOnly)
                        #else
                        Text("Save")
                        #endif
                    }
                    #if os(iOS)
                    .tint(.blue)
                    #endif
                    .disabled(!isValid || isSaving)
                }
            }
            .fileImporter(
                isPresented: $showingKeyImporter,
                allowedContentTypes: [.data, .text],
                allowsMultipleSelection: false
            ) { result in
                handleKeyImport(result)
            }
        }
        .adaptiveSoftScrollEdges()
        .overlay { if isSaving { ProgressView() } }
        .disabled(isSaving)
        .task(id: isSaving) {
            if isSaving { await saveKey() }
        }
        .onAppear {
            coordinator.clearFailure(for: .importKey)
        }
    }

    private var confirmationRole: ButtonRole? {
        #if os(iOS)
        if #available(iOS 26, *) { return .confirm }
        #endif
        return nil
    }

    private var isValid: Bool {
        !name.isEmpty && !keyContent.isEmpty
    }

    private func pasteKeyFromClipboard() {
        guard let key = Clipboard.readString() else { return }
        guard key.utf8.count <= SSHKeyGenerator.maximumKeyBytes else {
            error = String(localized: "Invalid key data")
            return
        }
        error = nil
        keyContent = Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
    }

    private func handleKeyImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            guard url.startAccessingSecurityScopedResource() else {
                self.error = String(localized: "Cannot access the selected file")
                return
            }
            defer { url.stopAccessingSecurityScopedResource() }

            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                guard let data = try handle.read(upToCount: SSHKeyGenerator.maximumKeyBytes + 1),
                      data.count <= SSHKeyGenerator.maximumKeyBytes,
                      String(data: data, encoding: .utf8) != nil else {
                    throw SSHKeyGeneratorError.invalidKeyData
                }
                error = nil
                keyContent = data

                // Auto-fill name from filename
                if name.isEmpty {
                    let filename = url.deletingPathExtension().lastPathComponent
                    name = filename.replacingOccurrences(of: "id_", with: "").capitalized + " Key"
                }
            } catch {
                self.error = String(format: String(localized: "Failed to read key file: %@"), error.localizedDescription)
            }
        case .failure(let error):
            self.error = String(format: String(localized: "Failed to import key: %@"), error.localizedDescription)
        }
    }

    private func saveKey() async {
        error = nil

        guard let entry = await coordinator.storeImportedKey(
            name: name,
            privateKey: keyContent,
            passphrase: passphrase.isEmpty ? nil : passphrase
        ) else {
            isSaving = false
            return
        }
        onSave(entry)
        dismiss()
    }

    private var presentedError: String? {
        if let error {
            return error
        }
        guard let failure = coordinator.failure(for: .importKey) else {
            return nil
        }
        return SSHKeySettingsFailurePresentation.message(
            for: .importKey,
            failure: failure
        )
    }
}
