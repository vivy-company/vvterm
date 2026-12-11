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

    #if os(iOS)
    private func visibilityBinding(for tabID: ConnectionViewTabID) -> Binding<Bool> {
        Binding(
            get: { viewTabConfig.isTabVisible(tabID) },
            set: { viewTabConfig.setVisibility(for: tabID, isVisible: $0) }
        )
    }
    #endif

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
