import SwiftUI

struct NavigationStatsSettingsView: View {
    let statsPreferencesStore: PreferencesStore

    #if os(iOS)
    @AppStorage(ServerListLayout.defaultsKey) private var serverListLayout = ServerListLayout.defaultValue
    #endif
    @EnvironmentObject private var viewTabConfig: ViewTabConfigurationManager
    @State private var isShowingStatsAppearance = false

    var body: some View {
        Form {
            #if os(iOS)
            Section("Server List") {
                Picker("Layout", selection: $serverListLayout) {
                    Text("Server List").tag(ServerListLayout.list)
                    Text("Grouped by Server").tag(ServerListLayout.grouped)
                }
                .accessibilityIdentifier("vvterm.settings.serverListLayout")
            }

            Section {
                if viewTabConfig.currentVisibleTabs.isEmpty {
                    Text("At least one server view must remain enabled.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewTabConfig.tabOrder) { tab in
                        HStack(spacing: 12) {
                            Label(tab.localizedKey, systemImage: tab.icon)
                                .labelStyle(.titleAndIcon)

                            Spacer(minLength: 8)

                            Toggle("", isOn: visibilityBinding(for: tab.id))
                                .labelsHidden()
                        }
                    }
                    .onMove(perform: viewTabConfig.moveTab)
                }

                Button("Reset to Defaults") {
                    viewTabConfig.resetToDefaults()
                }
            } header: {
                HStack {
                    Text("Views")
                    Spacer()
                    EditButton()
                }
            } footer: {
                Text("Choose which views appear. Drag rows to change their order.")
            }
            #elseif os(macOS)
            Section("Sidebar") {
                ForEach(Array(viewTabConfig.tabOrder.enumerated()), id: \.element) { index, tab in
                    sidebarButtonRow(tab, at: index)
                }
                .onMove(perform: viewTabConfig.moveTab)

                Button("Reset to Defaults", action: viewTabConfig.resetSidebarButtons)
            }
            #endif

            Section {
                Picker("Open Servers In", selection: defaultTabBinding) {
                    #if os(macOS)
                    ForEach(ConnectionViewTabID.allCases) { tab in
                        Label(tab.localizedKey, systemImage: tab.icon)
                            .tag(tab.id)
                    }
                    #else
                    ForEach(viewTabConfig.currentVisibleTabs) { tab in
                        Label(tab.localizedKey, systemImage: tab.icon)
                            .tag(tab.id)
                    }
                    #endif
                }
            } header: {
                Text("Startup")
            } footer: {
                #if os(macOS)
                Text("Choose which tab opens when connecting to a server.")
                #else
                Text("VVTerm uses the first enabled view if this view is unavailable.")
                #endif
            }

            Section("View Options") {
                Button {
                    isShowingStatsAppearance = true
                } label: {
                    HStack(spacing: 12) {
                        SettingsNavigationIcon(systemImage: "chart.bar.xaxis", color: .green)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Activity Monitor")
                            Text("Appearance and layout")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 8)

                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("vvterm.settings.navigationAndStats.statsAppearance")
            }
        }
        .statsDetailPresentation(
            isPresented: $isShowingStatsAppearance,
            size: StatsPresentationSize.large
        ) {
            StatsAppearanceSettingsSheet(store: statsPreferencesStore)
        }
        .formStyle(.grouped)
        .adaptiveSoftScrollEdges()
        .accessibilityIdentifier("vvterm.settings.page.navigationAndStats")
    }

    #if os(macOS)
    private func sidebarButtonRow(_ tab: ConnectionViewTabID, at index: Int) -> some View {
        let title: LocalizedStringKey = switch tab {
        case .terminal: "New Terminal"
        case .files: "New Files"
        case .stats: "Activity Monitor"
        }
        return HStack {
            Toggle(isOn: visibilityBinding(for: tab)) {
                Label(title, systemImage: tab.icon)
            }
            .labelStyle(.titleAndIcon)
            .toggleStyle(.checkbox)
            .accessibilityIdentifier("vvterm.sidebar.button.\(tab.rawValue)")
            Spacer()
            Button {
                viewTabConfig.moveTab(from: IndexSet(integer: index), to: index - 1)
            } label: {
                Label("Move Up", systemImage: "chevron.up")
            }
            .disabled(index == 0)
            .help("Move Up")
            Button {
                viewTabConfig.moveTab(from: IndexSet(integer: index), to: index + 2)
            } label: {
                Label("Move Down", systemImage: "chevron.down")
            }
            .disabled(index + 1 == viewTabConfig.tabOrder.count)
            .help("Move Down")
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
    }
    #endif

    private func visibilityBinding(for tabID: ConnectionViewTabID) -> Binding<Bool> {
        Binding(
            get: { viewTabConfig.isTabVisible(tabID) },
            set: { viewTabConfig.setVisibility(for: tabID, isVisible: $0) }
        )
    }

    private var defaultTabBinding: Binding<ConnectionViewTabID> {
        Binding(
            get: {
                #if os(macOS)
                viewTabConfig.configuration.defaultTab
                #else
                viewTabConfig.effectiveDefaultTab()
                #endif
            },
            set: { viewTabConfig.setDefaultTab($0) }
        )
    }
}
