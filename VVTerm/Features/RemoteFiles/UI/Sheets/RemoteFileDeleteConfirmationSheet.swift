import SwiftUI

struct RemoteFileDeleteConfirmationSheet: View {
    let entry: RemoteFileEntry
    let message: String
    let onCancel: () -> Void
    let onDelete: () -> Void

    var body: some View {
        #if os(iOS)
        NavigationStack {
            content
                .navigationTitle(String(localized: "Delete"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        SheetDismissButton(title: "Cancel", action: onCancel)
                    }

                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Delete"), role: .destructive) {
                            onDelete()
                        }
                    }
                }
        }
        .adaptiveSoftScrollEdges()
        #else
        VStack(alignment: .leading, spacing: 18) {
            Text(String(localized: "Delete"))
                .font(.title2.weight(.semibold))

            content

            HStack {
                Spacer()

                SheetDismissButton(title: "Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)

                Button(String(localized: "Delete"), role: .destructive) {
                    onDelete()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        #endif
    }

    private var content: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: "trash.fill")
                        .font(.title2)
                        .foregroundStyle(.red)
                        .frame(width: 36, height: 36)
                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.name)
                            .font(.headline)

                        Text(entry.path)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                Text(message)
                    .foregroundStyle(.secondary)
            }
        }
        #if os(iOS)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        #endif
    }
}
