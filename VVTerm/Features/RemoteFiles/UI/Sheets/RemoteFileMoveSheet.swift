import SwiftUI

struct RemoteFileMoveSheet: View {
    let entry: RemoteFileEntry
    @Binding var destinationDirectory: String
    let onLoadDirectories: (String) async throws -> [RemoteFileEntry]
    let isSubmitting: Bool
    let onCancel: () -> Void
    let onMove: () -> Void

    @State private var currentDirectory: String
    @State private var directories: [RemoteFileEntry] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    init(
        entry: RemoteFileEntry,
        destinationDirectory: Binding<String>,
        onLoadDirectories: @escaping (String) async throws -> [RemoteFileEntry],
        isSubmitting: Bool,
        onCancel: @escaping () -> Void,
        onMove: @escaping () -> Void
    ) {
        self.entry = entry
        _destinationDirectory = destinationDirectory
        self.onLoadDirectories = onLoadDirectories
        self.isSubmitting = isSubmitting
        self.onCancel = onCancel
        self.onMove = onMove
        _currentDirectory = State(initialValue: destinationDirectory.wrappedValue)
    }

    var body: some View {
        Group {
            #if os(iOS)
            NavigationStack {
                moveContent
                    .navigationTitle(String(localized: "Move"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            SheetDismissButton(title: "Cancel", action: onCancel)
                        }

                        ToolbarItem(placement: .confirmationAction) {
                            SheetConfirmationButton(title: "Move", isWorking: isSubmitting, action: onMove)
                            .disabled(destinationDirectory.isEmpty || isSubmitting)
                        }
                    }
            }
            #else
            VStack(alignment: .leading, spacing: 18) {
                Text(String(localized: "Move"))
                    .font(.title2.weight(.semibold))

                moveContent

                HStack {
                    Spacer()

                    SheetDismissButton(title: "Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)

                    Button {
                        onMove()
                    } label: {
                        RemoteFileSheetActionLabel(
                            title: String(localized: "Move"),
                            isSubmitting: isSubmitting
                        )
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(destinationDirectory.isEmpty || isSubmitting)
                }
            }
            .padding(20)
            #endif
        }
        .task(id: currentDirectory) {
            await loadDirectories()
        }
        .adaptiveSoftScrollEdges()
    }

    private var moveContent: some View {
        Form {
            Section(String(localized: "Item")) {
                HStack(spacing: 12) {
                    Image(systemName: entry.iconName)
                        .font(.system(size: 22, weight: .medium))
                        .frame(width: 36, height: 36)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                            .font(.headline)
                            .lineLimit(2)

                        Text(entry.path)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(2)
                    }
                }
                .padding(.vertical, 4)
            }

            Section(String(localized: "Selected Folder")) {
                selectedDestinationRow
            }

            Section(String(localized: "Choose Folder")) {
                if currentDirectory != "/" {
                    Button {
                        navigate(to: RemoteFilePath.parent(of: currentDirectory))
                    } label: {
                        pickerRow(
                            title: String(localized: "Up"),
                            systemImage: "arrow.up",
                            iconColor: .accentColor
                        )
                    }
                }

                Button {
                    navigate(to: "/")
                } label: {
                    pickerRow(
                        title: String(localized: "Root"),
                        systemImage: "externaldrive",
                        iconColor: .accentColor
                    )
                }

                if isLoading {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(String(localized: "Loading folders…"))
                            .foregroundStyle(.secondary)
                    }
                } else if let errorMessage {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        Button(String(localized: "Retry")) {
                            Task { await loadDirectories() }
                        }
                    }
                } else if directories.isEmpty {
                    Text(String(localized: "No subfolders in this location."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(directories.enumerated()), id: \.element.id) { _, directory in
                        Button {
                            navigate(to: directory.path)
                        } label: {
                            pickerRow(
                                title: directory.name,
                                systemImage: "folder",
                                iconColor: .accentColor,
                                showsCheckmark: currentDirectory == directory.path
                            )
                        }
                    }
                }
            }
        }
        #if os(iOS)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        #endif
    }

    private var selectedDestinationRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.badge.checkmark")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .background(
                    Color.accentColor.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 4) {
                Text(folderDisplayName(for: destinationDirectory))
                    .font(.headline)
                    .lineLimit(1)

                Text(destinationDirectory)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private func pickerRow(
        title: String,
        systemImage: String,
        iconColor: Color,
        showsCheckmark: Bool = false
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(iconColor)

            Text(title)
                .foregroundStyle(.primary)

            Spacer()

            if showsCheckmark {
                Image(systemName: "checkmark")
                    .foregroundStyle(Color.accentColor)
            }
        }
    }

    @MainActor
    private func loadDirectories() async {
        isLoading = true
        errorMessage = nil
        do {
            directories = try await onLoadDirectories(currentDirectory)
        } catch {
            directories = []
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func navigate(to path: String) {
        let normalizedPath = RemoteFilePath.normalize(path)
        currentDirectory = normalizedPath
        destinationDirectory = normalizedPath
    }

    private func folderDisplayName(for path: String) -> String {
        let normalizedPath = RemoteFilePath.normalize(path)
        guard normalizedPath != "/" else { return String(localized: "Root") }
        return URL(fileURLWithPath: normalizedPath).lastPathComponent
    }
}
