import SwiftUI

struct RemoteSessionAttachPromptSheet: View {
    let prompt: RemoteSessionAttachPrompt
    let onConfirm: (RemoteSessionAttachSelection) -> Void

    private var hasSessions: Bool {
        !prompt.existingSessions.isEmpty || !prompt.rexSessions.isEmpty
    }

    private var title: String {
        String(format: String(localized: "Choose %@ session"), prompt.backendName)
    }

    private var createTitle: LocalizedStringKey {
        prompt.backendIdentifier == .rex ? "New Tab" : "New session"
    }

    private var skipTitle: String {
        prompt.allowsPlainShell ? String(format: String(localized: "Skip %@"), prompt.backendName) : String(localized: "Cancel")
    }

    var body: some View {
        #if os(iOS)
        NavigationStack {
            VStack(spacing: 0) {
                contentBody
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                Divider()
                actionRow
                    .background(Color(uiColor: .systemGroupedBackground))
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    closeButton
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled()
        }
        .adaptiveSoftScrollEdges()
        #else
        VStack(spacing: 0) {
            macHeader

            Divider()

            contentBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            actionRow
        }
        .frame(minWidth: 520, minHeight: 500)
        #endif
    }

    #if os(macOS)
    private var macHeader: some View {
        DialogSheetHeader(title: LocalizedStringKey(title)) {
            confirm(.plainShell)
        }
    }
    #endif

    @ViewBuilder
    private var contentBody: some View {
        if hasSessions {
            #if os(macOS)
            Form { sessionSections }
                .formStyle(.grouped)
            #else
            List { sessionSections }
                .listStyle(.insetGrouped)
            #endif
        } else {
            VStack {
                Spacer(minLength: 0)
                noSessionsView
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
        }
    }

    @ViewBuilder
    private var sessionSections: some View {
        if !prompt.existingSessions.isEmpty {
            Section {
                ForEach(prompt.existingSessions) { session in
                    sessionRow(session.displayName, details: sessionDetailsText(for: session), attachment: session.attachment)
                }
            } header: {
                Text("Existing sessions")
            } footer: {
                Text("Select a session to attach immediately.")
            }
        }

        ForEach(prompt.rexSessions) { session in
            Section {
                ForEach(session.terminals) { terminal in
                    rexRow(terminal)
                }
                if session.terminals.isEmpty {
                    Button {
                        confirm(.newRexWindow(sessionID: session.id))
                    } label: {
                        Label("New terminal in this session", systemImage: "plus.rectangle")
                    }
                }
            } header: {
                HStack {
                    Text(session.label.isEmpty ? String(localized: "Untitled session") : session.label)
                        .textCase(nil)
                    Spacer()
                    Text(session.id.suffix(8)).monospaced().foregroundStyle(.secondary)
                }
            }
        }
    }

    private func rexRow(_ terminal: RexRemoteSessionBackend.Choice) -> some View {
        let labels = [terminal.window, terminal.label].compactMap { $0 }.filter { !$0.isEmpty }
        let activity = [terminal.program, terminal.title].compactMap { value in
            value?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }.filter { !$0.isEmpty }
        let title = activity.isEmpty ? labels : activity
        let details = (activity.isEmpty ? [] : labels) + [String(terminal.id.rawValue.suffix(8))]
        return sessionRow(
            title.isEmpty ? String(localized: "Terminal") : title.joined(separator: " · "),
            details: details.joined(separator: " · "),
            attachment: RemoteSessionAttachment(identifier: terminal.id, ownership: .external)
        )
    }

    private func sessionRow(_ title: String, details: String, attachment: RemoteSessionAttachment) -> some View {
        Button {
            confirm(.attachExisting(attachment))
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "terminal").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).lineLimit(attachment.identifier.backendIdentifier == .rex ? 2 : 1).truncationMode(.middle)
                    Text(details).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sessionDetailsText(for session: RemoteSessionSelectionInfo) -> String {
        var details: [String] = []
        if let attachedClientCount = session.attachedClientCount {
            details.append(
                attachedClientCount > 0
                    ? String(localized: "Attached")
                    : String(localized: "Detached")
            )
            if attachedClientCount == 1 {
                details.append(String(localized: "1 client"))
            } else {
                details.append(LocalizedFormat.string(
                    "%lld clients",
                    Int64(attachedClientCount)
                ))
            }
        }

        if let containerCount = session.containerCount {
            if containerCount == 1 {
                details.append(String(localized: "1 window"))
            } else {
                details.append(LocalizedFormat.string(
                    "%lld windows",
                    Int64(containerCount)
                ))
            }
        }

        return details.isEmpty ? String(localized: "Available") : details.joined(separator: " • ")
    }

    private var actionRow: some View {
        #if os(macOS)
        HStack(spacing: 12) {
            Button {
                confirm(.plainShell)
            } label: {
                Label(skipTitle, systemImage: "arrow.right.circle")
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 38)
                    .font(.callout.weight(.semibold))
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 220)

            Button {
                confirm(.createManaged)
            } label: {
                Label(createTitle, systemImage: "plus.rectangle.on.rectangle")
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 38)
                    .font(.callout.weight(.semibold))
                    .imageScale(.small)
                    .foregroundStyle(.white)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.accentColor)
                    )
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 220)
        }
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 20)
        #else
        VStack(spacing: 10) {
            Button {
                confirm(.createManaged)
            } label: {
                Label(createTitle, systemImage: "plus.rectangle.on.rectangle")
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 52)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .contentShape(Rectangle())
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.accentColor)
                    )
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .accessibilityIdentifier("tmuxNewSessionButton")

            Button {
                confirm(.plainShell)
            } label: {
                Label(skipTitle, systemImage: "arrow.right.circle")
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 52)
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .accessibilityIdentifier("tmuxSkipButton")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        #endif
    }

    #if os(iOS)
    private var closeButton: some View {
        Group {
            if #available(iOS 26, *) {
                Button(role: .cancel) { confirm(.plainShell) }
            } else {
                Button {
                    confirm(.plainShell)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityLabel("Close")
        .accessibilityIdentifier("tmuxCloseButton")
    }
    #endif

    private var noSessionsDescription: Text {
        prompt.allowsPlainShell
            ? Text("Create a new session, or continue without a remote session.")
            : Text("Create a new Rex session to connect.")
    }

    @ViewBuilder
    private var noSessionsView: some View {
        if #available(iOS 17.0, macOS 14.0, *) {
            ContentUnavailableView(
                String(format: String(localized: "No %@ sessions found"), prompt.backendName),
                systemImage: "terminal",
                description: noSessionsDescription
            )
        } else {
            VStack(spacing: 8) {
                Label(
                    String(format: String(localized: "No %@ sessions found"), prompt.backendName),
                    systemImage: "terminal"
                )
                    .font(.headline)
                noSessionsDescription
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.vertical, 8)
        }
    }

    private func confirm(_ selection: RemoteSessionAttachSelection) {
        onConfirm(selection)
    }
}
