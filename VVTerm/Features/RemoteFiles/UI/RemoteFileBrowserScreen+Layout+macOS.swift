#if os(macOS)
import AppKit
import SwiftUI

extension RemoteFileBrowserScreen {
    func browserContent(_ snapshot: Snapshot) -> some View {
        GeometryReader { proxy in
            let splitMetrics = makeSplitMetrics(
                totalWidth: proxy.size.width,
                showsPreview: shouldShowPreview(snapshot)
            )

            VStack(spacing: 0) {
                // Keep the same AppKit table between the first and second clicks.
                HSplitView {
                    fileTable(snapshot)
                        .frame(
                            minWidth: splitMetrics.showsPreview ? minimumTableWidth : 0,
                            maxWidth: .infinity, maxHeight: .infinity
                        )

                    if splitMetrics.showsPreview {
                        previewPanel(snapshot)
                            .frame(
                                minWidth: minimumPreviewWidth,
                                idealWidth: splitMetrics.previewIdealWidth,
                                maxWidth: splitMetrics.previewMaximumWidth,
                                maxHeight: .infinity
                            )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()
                pathBar(snapshot)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(canvasColor)
            .contextMenu {
                browserActionMenu(currentPath: snapshot.currentPath)
            }
        }
    }

    func previewPanel(_ snapshot: Snapshot) -> some View {
        RemoteFileInspectorView(
            selectedEntry: snapshot.selectedEntry,
            viewerPayload: snapshot.viewerPayload,
            isLoadingViewer: snapshot.isLoadingViewer,
            viewerError: snapshot.viewerError,
            directoryError: snapshot.directoryError,
            chrome: .sidebar,
            backgroundColor: canvasColor,
            previewBackgroundColor: raisedSurfaceColor,
            sectionBackgroundColor: raisedSurfaceColor,
            onLoadPreview: { entry in
                Task { await browser.loadPreview(for: entry, in: fileTab, server: server) }
            },
            onDownloadPreview: { entry in
                Task {
                    await browser.loadPreview(for: entry, in: fileTab, server: server, allowLargeDownloads: true)
                }
            },
            onDownload: { entry in
                beginDownload(entry)
            },
            onShare: { entry in
                beginShare(entry)
            },
            onRename: { entry in
                beginRename(entry)
            },
            onMove: { entry in
                beginMove(entry)
            },
            onEditPermissions: { entry in
                guard canEditPermissions(for: entry) else { return }
                beginEditPermissions(entry)
            },
            onDelete: { entry in
                requestDelete([entry])
            },
            onClose: {
                browser.clearViewer(for: fileTab)
            },
            onSaveText: { entry, text in
                try await browser.saveTextPreview(text, for: entry, in: fileTab, server: server)
            }
        )
        .frame(maxHeight: .infinity, alignment: .top)
        .background(canvasColor)
    }

    func shouldShowPreview(_ snapshot: Snapshot) -> Bool {
        (snapshot.selectedEntry != nil && platformState.showsSelectionDetails)
            || snapshot.viewerPayload != nil || snapshot.viewerError != nil || snapshot.isLoadingViewer
    }

    func pathBar(_ snapshot: Snapshot) -> some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    breadcrumbButton(
                        title: server.name,
                        systemImage: "server.rack",
                        isCurrent: snapshot.currentPath == "/"
                    ) {
                        Task {
                            await browser.openBreadcrumb(
                                .init(title: server.name, path: "/"),
                                in: fileTab,
                                server: server
                            )
                        }
                    }

                    ForEach(Array(snapshot.breadcrumbs.dropFirst().enumerated()), id: \.element.id) { index, breadcrumb in
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)

                        breadcrumbButton(
                            title: breadcrumb.title,
                            systemImage: "folder.fill",
                            isCurrent: index == snapshot.breadcrumbs.dropFirst().count - 1
                        ) {
                            Task { await browser.openBreadcrumb(breadcrumb, in: fileTab, server: server) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            }

            Divider()

            HStack {
                Spacer(minLength: 0)

                Text(footerStatusLabel(snapshot))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .background(chromeSurfaceColor)
    }

    func footerStatusLabel(_ snapshot: Snapshot) -> String {
        let selectedPaths = effectiveSelection(in: snapshot)
        var parts: [String] = []

        if selectedPaths.isEmpty {
            parts.append(itemCountLabel(for: snapshot.entries.count))
            if snapshot.isTruncated {
                parts.append(String(localized: "Listing truncated"))
            }
        } else {
            parts.append(selectionCountLabel(for: selectedPaths.count))
            if let totalBytes = totalSelectedBytes(for: selectedPaths, in: snapshot.listing) {
                parts.append(
                    String(
                        format: String(localized: "%@ total"),
                        RemoteFileByteCountFormatter.string(from: totalBytes)
                    )
                )
            }
        }

        if let availableBytes = snapshot.filesystemStatus?.availableBytes {
            parts.append(
                String(
                    format: String(localized: "%@ available"),
                    RemoteFileByteCountFormatter.string(from: availableBytes)
                )
            )
        }

        return parts.joined(separator: ", ")
    }

    func selectionCountLabel(for count: Int) -> String {
        count == 1
            ? String(localized: "1 selected")
            : String(format: String(localized: "%lld selected"), Int64(count))
    }

    private func totalSelectedBytes(for paths: Set<String>, in listing: RemoteFileListing) -> UInt64? {
        var total: UInt64?
        for path in paths {
            guard let entry = listing.entry(at: path), entry.type != .directory, let size = entry.size else { continue }
            let result = (total ?? 0).addingReportingOverflow(size)
            if result.overflow { return .max }
            total = result.partialValue
        }
        return total
    }

    func breadcrumbButton(
        title: String,
        systemImage: String,
        isCurrent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(systemImage == "server.rack" ? Color.accentColor : folderTint)

                Text(title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(isCurrent ? .primary : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }

    var folderTint: Color {
        Color(nsColor: .systemBlue)
    }

    var canvasColor: Color {
        Color(nsColor: .windowBackgroundColor)
    }

    var minimumPreviewWidth: CGFloat {
        220
    }

    var maximumPreviewWidth: CGFloat {
        440
    }

    var minimumTableWidth: CGFloat {
        220
    }

    func makeSplitMetrics(totalWidth: CGFloat, showsPreview: Bool) -> (showsPreview: Bool, previewIdealWidth: CGFloat, previewMaximumWidth: CGFloat) {
        guard showsPreview else {
            return (false, 0, 0)
        }

        let splitDividerAllowance: CGFloat = 12
        let availablePreviewWidth = totalWidth - minimumTableWidth - splitDividerAllowance

        guard availablePreviewWidth >= minimumPreviewWidth else {
            return (false, 0, 0)
        }

        let previewMaximumWidth = min(maximumPreviewWidth, availablePreviewWidth)
        let previewIdealWidth = min(
            previewMaximumWidth,
            max(minimumPreviewWidth, totalWidth * 0.34)
        )

        return (true, previewIdealWidth, previewMaximumWidth)
    }

    var chromeSurfaceColor: Color {
        Color(nsColor: .windowBackgroundColor)
    }

    var raisedSurfaceColor: Color {
        Color(nsColor: .controlBackgroundColor)
    }
}
#endif
