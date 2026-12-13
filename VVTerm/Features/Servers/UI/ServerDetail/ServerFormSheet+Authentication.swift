import SwiftUI

extension ServerFormSheet {
    @ViewBuilder
    var authSection: some View {
        Section {
            Picker("Transport", selection: Binding(
                get: { form.transportSelection },
                set: { form.changeTransport(to: $0) }
            )) {
                ForEach(ServerTransportSelection.allCases) { transport in
                    if transport == .rex {
                        Label(transport.displayName, image: transport.icon).tag(transport)
                    } else {
                        Label(transport.displayName, systemImage: transport.icon).tag(transport)
                    }
                }
            }
            .accessibilityIdentifier("vvterm.serverForm.transport")

            if form.transportSelection == .eternalTerminal {
                TextField("ET Port", text: $form.eternalTerminalPort, prompt: Text("2022"))
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif

                Text(String(localized: "Eternal Terminal uses SSH to start etterminal, then connects directly to etserver. Install Eternal Terminal on the host and allow inbound TCP traffic to the ET port."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if form.transportSelection == .cloudflare {
                Picker("Cloudflare Access", selection: $form.cloudflareAccessMode) {
                    ForEach(CloudflareAccessMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                switch form.cloudflareAccessMode {
                case .oauth:
                    Text(String(localized: "OAuth login will open in browser. Team/App domain values are auto-discovered from host."))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if showCloudflareOverrides {
                        TextField("Team Domain Override", text: $form.cloudflareTeamDomainOverride, prompt: Text("team.cloudflareaccess.com"))
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif

                        Button("Hide Overrides") {
                            showCloudflareOverrides = false
                        }
                    } else {
                        Button("Set Team Domain Override") {
                            showCloudflareOverrides = true
                        }
                    }

                case .serviceToken:
                    TextField("Service Token Client ID", text: $form.cloudflareClientID, prompt: Text(String(localized: "Required")))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    SecureField("Service Token Client Secret", text: $form.cloudflareClientSecret, prompt: Text(String(localized: "Required")))
                }
            }

            if case .socket = form.parsedRexAddress {
                Text("VVTerm can only connect to sockets its sandbox can access. For a socket outside the app, use SSH or HTTPS.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if form.effectiveMode == .rex {
                Text("Enter an SSH login, a private HTTPS endpoint with a trusted certificate, or an accessible local socket path.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if form.transportSelection != .tailscale {
                Picker("Method", selection: $form.authMethod) {
                    ForEach(AuthMethod.allCases) { method in
                        Label(method.displayName, systemImage: method.icon)
                            .tag(method)
                    }
                }

                switch form.authMethod {
                case .password:
                    SecureField("Password", text: $form.password, prompt: Text(String(localized: "Required")))
                        #if os(iOS)
                        .textContentType(.password)
                        #endif

                case .sshKey:
                    keyInputView

                case .sshKeyWithPassphrase:
                    keyInputView
                    SecureField("Key Passphrase", text: $form.sshPassphrase, prompt: Text(String(localized: "Optional")))
                }
            } else {
                Text(String(localized: "Uses server-side Tailscale SSH policy. No password or SSH key is required."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            sectionHeader("Authentication")
        }
    }

    var iconSection: some View {
        Section {
            ServerIconPicker(
                selection: $form.iconSelection,
                connectionMode: form.effectiveMode,
                detectedSystemIdentity: form.currentDetectedSystemIdentity,
                isDetecting: isTestingConnection
            )
        } header: {
            sectionHeader("Icon")
        }
    }

    var sessionSection: some View {
        Section {
            Toggle("Use a persistent session", isOn: $form.remoteSessionEnabled)

            if form.remoteSessionEnabled {
                Picker("Use", selection: $form.remoteSessionBackendIdentifier) {
                    ForEach(remoteSessionBackends, id: \.identifier) { backend in
                        RemoteSessionBackendLabel(backend: backend)
                            .tag(backend.identifier)
                            .disabled(
                                (hasCustomStartupCommand && backend.managedStartupCommandSupport == .unsupported)
                                    || (backend.identifier == .rex && !form.transportSelection.connectionMode.supportsRexPersistence)
                            )
                    }
                }

                Picker("On connect", selection: $form.remoteSessionStartupBehavior) {
                    ForEach(RemoteSessionStartupBehavior.allCases) { behavior in
                        Text(behavior.displayName).tag(behavior)
                    }
                }
            }
        } header: {
            sectionHeader("Session Persistence")
        } footer: {
            if form.remoteSessionEnabled {
                if let backend = unsupportedManagedStartupBackend {
                    Text(
                        String(
                            format: String(
                                localized: "%@ does not support custom startup commands yet."
                            ),
                            backend.displayName
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.red)
                } else if form.remoteSessionBackendIdentifier == .rex {
                    Text("Requires a running Rex server and the rex command on a POSIX SSH host.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(form.remoteSessionStartupBehavior.descriptionText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    var securitySection: some View {
        Section {
            Toggle(
                String(format: String(localized: "Require %@ to open this server"), appLockManager.biometryDisplayName),
                isOn: $form.requiresBiometricUnlock
            )
            .disabled(!appLockManager.isBiometryAvailable && !form.requiresBiometricUnlock)

            if !appLockManager.isBiometryAvailable,
               let message = appLockManager.biometryAvailabilityMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            sectionHeader("Security")
        }
    }

    var notesSection: some View {
        Section {
            TextEditor(text: $form.notes)
                .frame(minHeight: 56)
                #if os(iOS)
                .scrollContentBackground(.hidden)
                .background(Color.clear)
                #endif
        } header: {
            sectionHeader("Notes")
        }
    }

    var advancedSection: some View {
        Section {
            Toggle("Auto Wake-on-LAN", isOn: $form.autoWakeOnLANEnabled)
                .accessibilityIdentifier("vvterm.serverForm.wakeOnLAN.enabled")
        } header: {
            sectionHeader("Advanced")
                .accessibilityIdentifier("vvterm.serverForm.advanced")
        } footer: {
            Text("For servers on the same local network.")
        }
    }

    @ViewBuilder
    var errorSection: some View {
        if let error = operationFailureMessage {
            Section {
                Text(error)
                    .foregroundStyle(.red)
            }
        }
    }

    // MARK: - Key Input View

    @ViewBuilder
    private var keyInputView: some View {
        // Stored keys picker
        if !operations.storedKeys.isEmpty {
            Picker("Stored Key", selection: selectedStoredKeyIDBinding) {
                Text("Select a key...").tag(nil as UUID?)
                ForEach(operations.storedKeys) { key in
                    HStack {
                        Image(systemName: key.hasPassphrase ? "lock.shield.fill" : "key.fill")
                        Text(key.name)
                    }
                    .tag(key.id as UUID?)
                }
            }
        }

        Button("Add to Keychain") {
            showingAddKeySheet = true
        }
    }

    private var selectedStoredKeyIDBinding: Binding<UUID?> {
        Binding(
            get: { operations.selectedStoredKeyID },
            set: { selectedID in
                guard let selectedID else {
                    operations.clearStoredKeySelection()
                    return
                }
                operations.selectStoredKey(id: selectedID) { loadedKey in
                    applyStoredKey(loadedKey)
                }
            }
        )
    }

    func applyStoredKey(_ loadedKey: ServerFormStoredKeyLoad) {
        if let privateKey = loadedKey.privateKey {
            if form.sshKey != privateKey {
                programmaticSSHKeyValue = privateKey
            }
            form.sshKey = privateKey
        }
        form.sshPassphrase = loadedKey.passphrase ?? ""
        form.authMethod = form.sshPassphrase.isEmpty ? .sshKey : .sshKeyWithPassphrase
        form.sshPublicKey = loadedKey.publicKey
    }

    // MARK: - Connection Test

    func resetConnectionTestState() {
        operations.resetConnectionTest()
    }

    func handleCredentialIntentChange() {
        operations.invalidateCredentialLoading()
        resetConnectionTestState()
    }
}
