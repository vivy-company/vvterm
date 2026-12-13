import SwiftUI

struct RemoteFileSheetActionLabel: View {
    let title: String
    let isSubmitting: Bool

    var body: some View {
        Text(title)
            .opacity(isSubmitting ? 0 : 1)
            .overlay {
                if isSubmitting {
                    ProgressView()
                        .controlSize(.small)
                }
            }
    }
}

struct RemoteFileRenameSheet: View {
    let entry: RemoteFileEntry
    @Binding var proposedName: String
    let isSubmitting: Bool
    let onCancel: () -> Void
    let onRename: () -> Void

    var body: some View {
        #if os(iOS)
        NavigationStack {
            renameContent
                .navigationTitle(String(localized: "Rename"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        SheetDismissButton(title: "Cancel", action: onCancel)
                    }

                    ToolbarItem(placement: .confirmationAction) {
                        SheetConfirmationButton(title: "Rename", isWorking: isSubmitting, action: onRename)
                        .disabled(trimmedProposedName.isEmpty || isSubmitting)
                    }
                }
        }
        .adaptiveSoftScrollEdges()
        #else
        VStack(alignment: .leading, spacing: 18) {
            Text(String(localized: "Rename"))
                .font(.title2.weight(.semibold))

            renameContent

            HStack {
                Spacer()

                SheetDismissButton(title: "Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)

                Button {
                    onRename()
                } label: {
                    RemoteFileSheetActionLabel(
                        title: String(localized: "Rename"),
                        isSubmitting: isSubmitting
                    )
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedProposedName.isEmpty || isSubmitting)
            }
        }
        .padding(20)
        #endif
    }

    private var renameContent: some View {
        Form {
            Section(String(localized: "Item")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.name)
                        .font(.headline)

                    Text(entry.path)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 4)
            }

            Section(String(localized: "New Name")) {
                TextField(String(localized: "Name"), text: $proposedName)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
            }
        }
        #if os(iOS)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        #endif
    }

    private var trimmedProposedName: String {
        proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct RemoteFileCreateFolderSheet: View {
    let destinationPath: String
    @Binding var folderName: String
    let isSubmitting: Bool
    let onCancel: () -> Void
    let onCreate: () -> Void

    var body: some View {
        #if os(iOS)
        NavigationStack {
            createFolderContent
                .navigationTitle(String(localized: "New Folder"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        SheetDismissButton(title: "Cancel", action: onCancel)
                    }

                    ToolbarItem(placement: .confirmationAction) {
                        SheetConfirmationButton(title: "Create", isWorking: isSubmitting, action: onCreate)
                        .disabled(trimmedFolderName.isEmpty || isSubmitting)
                    }
                }
        }
        .adaptiveSoftScrollEdges()
        #else
        VStack(alignment: .leading, spacing: 18) {
            Text(String(localized: "New Folder"))
                .font(.title2.weight(.semibold))

            createFolderContent

            HStack {
                Spacer()

                SheetDismissButton(title: "Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)

                Button {
                    onCreate()
                } label: {
                    RemoteFileSheetActionLabel(
                        title: String(localized: "Create"),
                        isSubmitting: isSubmitting
                    )
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedFolderName.isEmpty || isSubmitting)
            }
        }
        .padding(20)
        #endif
    }

    private var createFolderContent: some View {
        Form {
            Section(String(localized: "Destination")) {
                Text(destinationPath)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .padding(.vertical, 4)
            }

            Section(String(localized: "Folder Name")) {
                TextField(String(localized: "Name"), text: $folderName)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
            }
        }
        #if os(iOS)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        #endif
    }

    private var trimmedFolderName: String {
        folderName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
