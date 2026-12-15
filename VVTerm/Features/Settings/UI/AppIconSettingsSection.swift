import SwiftUI

struct AppIconSettingsSection: View {
    @EnvironmentObject private var settings: AppIconSettings
    #if os(macOS)
    @State private var showingPicker = false
    #endif

    var body: some View {
        if settings.isSupported() {
            Section {
                #if os(iOS)
                NavigationLink {
                    AppIconPicker(settings: settings)
                        .navigationTitle("App Icon")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    label
                }
                .accessibilityIdentifier("vvterm.settings.appIcon")
                #else
                HStack {
                    label
                    Button("Choose…") { showingPicker = true }
                        .accessibilityIdentifier("vvterm.settings.appIcon")
                }
                .sheet(isPresented: $showingPicker) {
                    VStack(spacing: 0) {
                        HStack {
                            Text("App Icon").font(.headline)
                            Spacer()
                            Button("Done") { showingPicker = false }
                                .keyboardShortcut(.defaultAction)
                        }
                        .padding()
                        Divider()
                        AppIconPicker(settings: settings)
                    }
                    .frame(width: 500, height: 540)
                }
                #endif
            } footer: {
                #if os(macOS)
                Text("The Dock shows this icon while VVTerm is running.")
                #endif
            }
        }
    }

    private var label: some View {
        HStack(spacing: 12) {
            SelectedAppIcon(icon: settings.selected)
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            Text("App Icon")
            Spacer()
            Text(settings.selected.rawValue)
                .foregroundStyle(.secondary)
        }
    }
}

private enum IconPreviewStyle: String {
    case light, dark, tinted

    static let key = "appearance.iconPreview"

    func image(for icon: AppIcon) -> some View {
        Image(self == .tinted ? icon.previewName + "Tinted" : icon.previewName)
            .resizable()
            .environment(\.colorScheme, self == .dark ? .dark : .light)
    }
}

struct SelectedAppIcon: View {
    let icon: AppIcon
    #if os(iOS)
    @AppStorage(IconPreviewStyle.key) private var preview: IconPreviewStyle = .light
    #endif

    var body: some View {
        #if os(iOS)
        preview.image(for: icon)
        #else
        Image(icon.previewName).resizable()
        #endif
    }
}

private struct AppIconPicker: View {
    @EnvironmentObject private var storeManager: StoreManager
    @ObservedObject var settings: AppIconSettings
    @State private var showingUpgrade = false
    @State private var failed = false
    #if os(iOS)
    @AppStorage(IconPreviewStyle.key) private var preview: IconPreviewStyle = .light
    #else
    @State private var preview: IconPreviewStyle = NSApp.effectiveAppearance.bestMatch(
        from: [.aqua, .darkAqua]
    ) == .darkAqua ? .dark : .light
    #endif
    private static let iconSize: CGFloat = 56
    @ScaledMetric(relativeTo: .caption) private var labelWidth = AppIconPicker.iconSize

    var body: some View {
        let selected = settings.selected
        let column = GridItem(.adaptive(minimum: max(Self.iconSize, labelWidth)), spacing: 8)
        Form {
            ForEach(AppIcon.Collection.allCases, id: \.self) { collection in
                Section {
                    LazyVGrid(columns: [column], spacing: 16) {
                        ForEach(collection.icons, id: \.self) { icon in
                            iconButton(icon, selected: icon == selected)
                        }
                    }
                    .padding(.vertical, 8)
                } header: {
                    HStack {
                        Text(collection.title)
                        if collection.requiresPro && storeManager.accessState == .free {
                            ProBadge()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .adaptiveSoftScrollEdges()
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 8) {
                Picker("Preview", selection: $preview) {
                    Text("Light").tag(IconPreviewStyle.light)
                    Text("Dark").tag(IconPreviewStyle.dark)
                    Text("Tinted").tag(IconPreviewStyle.tinted)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("vvterm.appIcon.preview")
                #if os(iOS)
                Text("Preview only. Your Home Screen controls the icon style and tint.")
                #else
                Text("Preview only. The Dock follows the Mac appearance.")
                #endif
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
        .proUpgradePresentation(isPresented: $showingUpgrade, source: .settings)
        .alert("Could not change the app icon.", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        }
    }

    private func iconButton(_ icon: AppIcon, selected: Bool) -> some View {
        Button {
            Task {
                do {
                    try await settings.select(icon, access: storeManager.accessState)
                } catch AppIconSettings.SelectionError.proRequired {
                    showingUpgrade = true
                } catch {
                    failed = true
                }
            }
        } label: {
            VStack(spacing: 8) {
                preview.image(for: icon)
                    .frame(width: Self.iconSize, height: Self.iconSize)
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color.accentColor, lineWidth: 2)
                                .padding(-4)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if settings.pending == icon {
                            ProgressView().controlSize(.small).padding(4).background(.regularMaterial, in: Circle())
                        } else if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.body.bold())
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .background(.background, in: Circle())
                                .offset(x: 5, y: 5)
                        }
                    }
                    .accessibilityHidden(true)
                Text(icon.rawValue)
                    .font(.caption)
                    .fontWeight(selected ? .semibold : .regular)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 5)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(settings.pending != nil || (icon.collection.requiresPro && storeManager.accessState == .checking))
        .accessibilityHint(icon.collection.requiresPro && storeManager.accessState == .free ? Text("Upgrade to Pro") : Text(""))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("vvterm.appIcon.\(icon.rawValue)")
    }
}

private extension AppIcon.Collection {
    var title: LocalizedStringKey {
        switch self {
        case .vvterm: "VVTerm"
        case .cats: "Cats"
        case .night: "Night"
        case .keys: "Keycaps"
        }
    }
}
