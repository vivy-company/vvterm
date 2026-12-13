import SwiftUI

extension ServerFormSheet {
    @ViewBuilder
    private var connectionFormSections: some View {
        limitSection
        serverSection
        authSection
        iconSection
        if form.transportSelection != .rex {
            sessionSection
            if !form.remoteSessionEnabled || form.remoteSessionBackendIdentifier != .rex || hasCustomStartupCommand {
                RemoteShellStartupActionSection(
                    model: $form.remoteShellStartupAction,
                    remoteSessionEnabled: form.remoteSessionEnabled
                )
            }
        }
    }

    @ViewBuilder
    private var detailFormSections: some View {
        securitySection
        assignmentSection
        notesSection
        if isEditing {
            advancedSection
        }
        errorSection
    }

    private var styledFormContent: some View {
        Form {
            connectionFormSections
            detailFormSections
        }
        .formStyle(.grouped)
        .serverFormPlatformStyle(
            title: isEditing ? String(localized: "Edit Server") : String(localized: "Add Server")
        )
    }

    private var presentedFormContent: some View {
        styledFormContent
        .interactiveDismissDisabled(isSaving)
        .task {
            if let sourceServer {
                guard await appLockManager.authorizeProtectedServerAction(
                    sourceServer,
                    action: .edit
                ) else {
                    dismiss()
                    return
                }
                hasAuthorizedSourceAccess = true
            }
            operations.loadFormCredentials(for: sourceServer) { credentials in
                if let privateKey = credentials.privateKey,
                   let key = String(data: privateKey, encoding: .utf8) {
                    programmaticSSHKeyValue = key
                }
                guard let sourceServer else { return }
                form.apply(credentials, for: sourceServer)
            }
        }
            .serverFormPlatformActions(
                isEditing: isEditing,
                isSaving: isSaving,
                saveButtonDisabled: saveButtonDisabled,
                onCancel: { dismiss() },
                onSave: saveServer
            )
            .adaptiveSoftScrollEdges()
            .sheet(isPresented: $showingAddKeySheet) {
                AddSSHKeySheet(onSave: { entry in
                    operations.refreshStoredKeys(selecting: entry.id) { loadedKey in
                        applyStoredKey(loadedKey)
                    }
                })
                .adaptiveSoftScrollEdges()
            }
            .sheet(isPresented: $showingCreateWorkspace) {
                WorkspaceFormSheet(
                    serverManager: serverManager,
                    onSave: { workspace in
                        form.workspaceID = workspace.id
                    }
                )
                .adaptiveSoftScrollEdges()
            }
            .sheet(item: $localDiscoveryPresentation) { presentation in
                LocalDeviceDiscoverySheet(manager: presentation.manager) { discoveredHost in
                    applyPrefill(
                        ServerFormPrefill(
                            name: discoveredHost.displayName,
                            host: discoveredHost.host,
                            port: discoveredHost.port
                        )
                    )
                }
                .adaptiveSoftScrollEdges()
            }
            .limitReachedAlert(.servers, isPresented: serverLimitAlertBinding)
            .sshHostKeyTrustAlert(
                request: hostKeyTrustRequest,
                isPresented: hostKeyTrustBinding,
                onCancel: { _ in rejectHostKeyChallenge() },
                onApprove: { _ in approveHostKeyChallengeAndRetest() }
            )
    }

    private var lifecycleFormContent: some View {
        presentedFormContent
            .task(id: automaticConnectionTestSnapshot) {
                guard let snapshot = automaticConnectionTestSnapshot else { return }
                do {
                    try await Task.sleep(nanoseconds: 700_000_000)
                } catch {
                    return
                }
                guard snapshot == form.connectionSnapshot else { return }
                await runConnectionTest(force: false)
            }
            .onAppear {
                reconcileAssignmentWorkspace()
            }
            .onChange(of: operations.connectionTestFailure) { failure in
                if failure?.requiresCloudflareOverrides == true {
                    showCloudflareOverrides = true
                }
            }
            .onDisappear {
                operations.cancel()
            }
            .onChange(of: form.rexAddress) { _ in resetConnectionTestState() }
            .onChange(of: form.host) { _ in resetConnectionTestState() }
            .onChange(of: form.port) { _ in resetConnectionTestState() }
            .onChange(of: form.eternalTerminalPort) { _ in resetConnectionTestState() }
            .onChange(of: form.username) { _ in resetConnectionTestState() }
            .onChange(of: form.transportSelection) { _ in handleCredentialIntentChange() }
            .onChange(of: form.authMethod) { _ in handleCredentialIntentChange() }
    }

    var formContent: some View {
        lifecycleFormContent
            .onChange(of: form.workspaceID) { _ in
                reconcileAssignmentWorkspace()
                resetConnectionTestState()
            }
            .onChange(of: form.password) { _ in handleCredentialIntentChange() }
            .onChange(of: form.sshKey) { _ in
                if let programmaticSSHKeyValue,
                   form.sshKey == programmaticSSHKeyValue {
                    self.programmaticSSHKeyValue = nil
                } else {
                    operations.clearStoredKeySelection()
                    form.sshPublicKey = ""
                }
                resetConnectionTestState()
            }
            .onChange(of: form.sshPassphrase) { _ in handleCredentialIntentChange() }
            .onChange(of: form.sshPublicKey) { _ in handleCredentialIntentChange() }
            .onChange(of: form.cloudflareAccessMode) { _ in handleCredentialIntentChange() }
            .onChange(of: form.cloudflareClientID) { _ in handleCredentialIntentChange() }
            .onChange(of: form.cloudflareClientSecret) { _ in handleCredentialIntentChange() }
            .onChange(of: form.cloudflareTeamDomainOverride) { _ in handleCredentialIntentChange() }
    }

    @ViewBuilder
    private var assignmentSection: some View {
        Section {
            if assignmentWorkspaces.count > 1 {
                Picker("Workspace", selection: $form.workspaceID) {
                    ForEach(assignmentWorkspaces) { workspace in
                        HStack(spacing: 8) {
                            if stateStore.isWorkspaceLocked(workspace, hasProAccess: storeManager.allowsProFeatures) {
                                Image(systemName: "lock.fill")
                                    .foregroundStyle(.secondary)
                            } else {
                                Circle()
                                    .fill(Color.fromHex(workspace.colorHex))
                                    .frame(width: 8, height: 8)
                            }

                            Text(workspace.name)
                        }
                        .tag(Optional(workspace.id))
                    }
                }
            } else {
                LabeledContent("Workspace") {
                    if let selectedWorkspace {
                        HStack(spacing: 8) {
                            if stateStore.isWorkspaceLocked(selectedWorkspace, hasProAccess: storeManager.allowsProFeatures) {
                                Image(systemName: "lock.fill")
                                    .foregroundStyle(.secondary)
                            } else {
                                Circle()
                                    .fill(Color.fromHex(selectedWorkspace.colorHex))
                                    .frame(width: 8, height: 8)
                            }

                            Text(selectedWorkspace.name)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("No Workspace")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Picker("Environment", selection: $form.environment) {
                ForEach(selectedWorkspace?.environments ?? ServerEnvironment.builtInEnvironments) { env in
                    HStack {
                        Circle()
                            .fill(env.color)
                            .frame(width: 8, height: 8)
                        Text(env.displayName)
                    }
                    .tag(env)
                }
            }

            if let workspaceEnvironmentNotice {
                Text(workspaceEnvironmentNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if assignmentWorkspaces.count <= 1 {
                Button {
                    showingCreateWorkspace = true
                } label: {
                    Label("Create Workspace", systemImage: "folder.badge.plus")
                }
            }
        } header: {
            sectionHeader("Workspace")
        } footer: {
            if let workspaceAvailabilityHelpText {
                Text(workspaceAvailabilityHelpText)
            }
        }
    }

    @ViewBuilder
    private var limitSection: some View {
        if isAtLimit {
            Section {
                ProLimitBanner(
                    title: String(localized: "Server Limit Reached"),
                    message: String(
                        format: String(localized: "You've reached the free limit of %@. Pro unlocks unlimited servers, connections, and split panes."),
                        FreeTierLimitPresentation.serverCountDescription(stateStore.freeServerLimit)
                    )
                ) {
                    showingServerLimitAlert = true
                }
            }
        } else if !isEditing && !storeManager.allowsProFeatures {
            Section {
                UsageIndicator(
                    current: serverCount,
                    limit: stateStore.freeServerLimit,
                    label: String(localized: "Servers"),
                    showUpgrade: $showingServerLimitAlert
                )
            }
        }
    }

    private var serverSection: some View {
        Section {
            TextField("Name", text: $form.name, prompt: Text(String(localized: "My Server")))
                .accessibilityIdentifier("vvterm.serverForm.name")
                #if os(iOS)
                .textContentType(.name)
                #endif

            if form.transportSelection == .rex {
                TextField("Rex address", text: $form.rexAddress, prompt: Text(verbatim: "ssh://me@host, https://host, /sock"))
                    .accessibilityIdentifier("vvterm.serverForm.rexAddress")
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
            } else {
                HStack(spacing: 12) {
                    TextField("Host", text: $form.host, prompt: Text(String(localized: "203.0.113.10")))
                        .accessibilityIdentifier("vvterm.serverForm.host")
                        #if os(iOS)
                        .textContentType(.URL)
                        #endif
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif

                    TextField("Port", text: $form.port, prompt: Text("22"))
                        .accessibilityIdentifier("vvterm.serverForm.port")
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .multilineTextAlignment(.trailing)
                        .frame(width: 76)
                }

                TextField("Username", text: $form.username, prompt: Text(String(localized: "root")))
                    #if os(iOS)
                    .textContentType(.username)
                    #endif
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif

                Button {
                    presentLocalDiscovery()
                } label: {
                    Label(String(localized: "Pick from Local Discovery..."), systemImage: "dot.radiowaves.left.and.right")
                }
            }
        } header: {
            sectionHeader("Server")
        }
    }
}
