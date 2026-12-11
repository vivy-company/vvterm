#if os(macOS)
import SwiftUI

/// Compact header bar for non-terminal macOS surfaces (Files, Activity Monitor)
/// and the empty-terminal placeholder when a server has no open terminal tabs.
struct MacConnectionHeaderBar: View {
    let server: Server
    let selectedView: ConnectionViewTabID
    let selectedFileTab: RemoteFileTab?
    let isTerminalSurface: Bool
    let surfaceBackground: Color
    let foregroundColor: Color
    @ObservedObject var fileBrowser: RemoteFileBrowserStore
    let hasStatsTab: Bool
    let onFilesParent: () -> Void
    let onFilesRefresh: () -> Void
    let onFilesUpload: () -> Void
    let onFilesNewFolder: () -> Void
    let onFilesToggleHidden: () -> Void
    let onFilesCopyPath: () -> Void
    let onOpenNewTerminal: () -> Void
    let onOpenNewFiles: () -> Void
    let onOpenStats: () -> Void
    let onOpenSettings: () -> Void
    let onEditServer: () -> Void
    let onDuplicateServer: () -> Void
    let onDisconnect: () -> Void

    @EnvironmentObject private var windowChrome: MacWindowChromeState

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    MacWindowDragArea()
                    titleCluster
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                trailingControls
            }
            .padding(
                .leading,
                windowChrome.isSidebarCollapsed
                    ? windowChrome.metrics.collapsedDetailLeadingInset
                    : 12
            )
            .padding(.trailing, 10)
            .frame(height: windowChrome.metrics.headerHeight)

            if !isTerminalSurface {
                Divider()
            }
        }
        .background(surfaceBackground)
    }

    @ViewBuilder
    private var titleCluster: some View {
        HStack(spacing: 6) {
            leadingIcon

            Text(server.name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(foregroundColor.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.tail)

            if let subtitle = subtitleText, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(foregroundColor.opacity(0.54))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var leadingIcon: some View {
        switch selectedView {
        case .terminal:
            Image(systemName: "terminal")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(foregroundColor.opacity(0.70))
        case .files:
            Image(systemName: "folder")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(foregroundColor.opacity(0.70))
        case .stats:
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(foregroundColor.opacity(0.70))
        }
    }

    private var subtitleText: String? {
        switch selectedView {
        case .terminal:
            return nil
        case .files:
            guard let selectedFileTab else { return nil }
            return fileBrowser.currentPath(for: selectedFileTab)
        case .stats:
            return String(localized: "Activity Monitor")
        }
    }

    @ViewBuilder
    private var trailingControls: some View {
        HStack(spacing: 2) {
            if selectedView == .files {
                filesActionButtons
            }

            serverMenuButton
        }
    }

    @ViewBuilder
    private var filesActionButtons: some View {
        let hasTab = selectedFileTab != nil
        let currentPath = selectedFileTab.map { fileBrowser.currentPath(for: $0) } ?? "/"
        let showsHidden = selectedFileTab.map { fileBrowser.showHiddenFiles(for: $0) } ?? false

        MacCompactHeaderButton(
            systemImage: "arrow.turn.up.left",
            help: String(localized: "Parent"),
            foregroundColor: foregroundColor,
            isEnabled: hasTab && currentPath != "/",
            accessibilityIdentifier: "vvterm.header.filesParent",
            action: onFilesParent
        )

        MacCompactHeaderButton(
            systemImage: "arrow.clockwise",
            help: String(localized: "Refresh"),
            foregroundColor: foregroundColor,
            isEnabled: hasTab,
            accessibilityIdentifier: "vvterm.header.filesRefresh",
            action: onFilesRefresh
        )

        MacCompactHeaderButton(
            systemImage: "square.and.arrow.up",
            help: String(localized: "Upload…"),
            foregroundColor: foregroundColor,
            isEnabled: hasTab,
            accessibilityIdentifier: "vvterm.header.filesUpload",
            action: onFilesUpload
        )

        MacCompactHeaderButton(
            systemImage: "folder.badge.plus",
            help: String(localized: "New Folder…"),
            foregroundColor: foregroundColor,
            isEnabled: hasTab,
            accessibilityIdentifier: "vvterm.header.filesNewFolder",
            action: onFilesNewFolder
        )

        MacCompactHeaderButton(
            systemImage: showsHidden ? "eye.slash" : "eye",
            help: showsHidden
                ? String(localized: "Hide Hidden Files")
                : String(localized: "Show Hidden Files"),
            foregroundColor: foregroundColor,
            isActive: showsHidden,
            isEnabled: hasTab,
            accessibilityIdentifier: "vvterm.header.filesToggleHidden",
            action: onFilesToggleHidden
        )
    }

    private var serverMenuButton: some View {
        MacCompactHeaderMenu(
            systemImage: "ellipsis",
            help: String(localized: "Server Actions"),
            foregroundColor: foregroundColor,
            accessibilityIdentifier: "vvterm.header.serverMenu"
        ) {
            if selectedView == .files {
                Button {
                    onFilesCopyPath()
                } label: {
                    Label("Copy Path", systemImage: "document.on.document")
                }

                Divider()
            }

            Button {
                onOpenNewTerminal()
            } label: {
                Label("New Terminal", systemImage: "terminal")
            }

            Button {
                onOpenNewFiles()
            } label: {
                Label("New Files", systemImage: "folder")
            }

            Button {
                onOpenStats()
            } label: {
                Label(
                    hasStatsTab ? "Show Activity Monitor" : "Open Activity Monitor",
                    systemImage: "chart.bar.xaxis"
                )
            }

            Divider()

            Button {
                onOpenSettings()
            } label: {
                Label("Settings", systemImage: "gear")
            }

            Button {
                onEditServer()
            } label: {
                Label("Edit Server", systemImage: "pencil")
            }

            Button {
                onDuplicateServer()
            } label: {
                Label("Duplicate", systemImage: "plus.square.on.square")
            }

            Divider()

            Button(role: .destructive) {
                onDisconnect()
            } label: {
                Label("Disconnect", systemImage: "xmark.circle")
            }
        }
    }
}
#endif
