import SwiftUI

struct StatsAppearancePreviewContent: View {
    let preferences: StatsPreferences

    var body: some View {
        let snapshot = StatsPreviewFixture.presentationSnapshot

        StatsBlocksContent(
            serverName: String(localized: "demo-server"),
            snapshot: snapshot,
            preferences: preferences,
            storageVolumes: VolumeVisibilityPolicy.normalized(snapshot.stats.volumes),
            hiddenStorageVolumeIDs: [],
            backgroundColor: .clear,
            surface: .grouped,
            constrainsWidth: false,
            usesPagePadding: false,
            isDockerUnlocked: true,
            showsCustomizationEntryPoint: false,
            customizeAction: nil,
            dockerUpgradeAction: nil,
            terminateProcess: nil,
            loadProcesses: nil,
            loadDockerStats: nil,
            performDockerAction: nil,
            loadStorageHealth: nil,
            setStorageVolumeVisibility: { _, _ in },
            setStorageVolumesVisibility: { _, _ in }
        )
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

nonisolated enum StatsGridLayoutPolicy {
    static func columns(
        for availableWidth: CGFloat,
        minimumColumnWidth: CGFloat,
        spacing: CGFloat,
        division: ClosedRange<CGFloat>?
    ) -> [CGRect] {
        let width = availableWidth.isFinite ? max(0, availableWidth) : max(0, minimumColumnWidth)
        let gap = spacing.isFinite ? max(0, spacing) : 0
        if let division,
           division.lowerBound.isFinite, division.upperBound.isFinite {
            let leadingEnd = division.lowerBound - gap / 2
            let trailingStart = division.upperBound + gap / 2
            if leadingEnd > 0, trailingStart < width,
               leadingEnd >= minimumColumnWidth, width - trailingStart >= minimumColumnWidth {
                return [
                    CGRect(x: 0, y: 0, width: leadingEnd, height: 0),
                    CGRect(x: trailingStart, y: 0, width: width - trailingStart, height: 0)
                ]
            }
        }
        let count = columnCount(for: width, minimumColumnWidth: minimumColumnWidth, spacing: gap)
        let columnWidth = max(0, (width - CGFloat(count - 1) * gap) / CGFloat(count))
        return (0..<count).map {
            CGRect(x: CGFloat($0) * (columnWidth + gap), y: 0, width: columnWidth, height: 0)
        }
    }

    static func minimumGridWidth(
        for columnCount: Int,
        minimumColumnWidth: CGFloat,
        spacing: CGFloat
    ) -> CGFloat {
        let safeColumnCount = max(1, columnCount)
        return CGFloat(safeColumnCount) * max(0, minimumColumnWidth)
            + CGFloat(safeColumnCount - 1) * max(0, spacing)
    }

    static func columnCount(
        for availableWidth: CGFloat,
        minimumColumnWidth: CGFloat,
        spacing: CGFloat
    ) -> Int {
        guard availableWidth > 0 else { return 1 }
        if availableWidth >= minimumGridWidth(
            for: 3,
            minimumColumnWidth: minimumColumnWidth,
            spacing: spacing
        ) {
            return 3
        }
        if availableWidth >= minimumGridWidth(
            for: 2,
            minimumColumnWidth: minimumColumnWidth,
            spacing: spacing
        ) {
            return 2
        }
        return 1
    }
}

struct StatsCardsGridLayout: Layout {
    let minimumColumnWidth: CGFloat
    let spacing: CGFloat
    let preferredColumnSpans: [Int]
    var division: ClosedRange<CGFloat>? = nil

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.measurement = nil
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) -> CGSize {
        let measurement = measurement(for: proposal.width, subviews: subviews)
        cache.measurement = measurement
        return measurement.size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) {
        let resolvedMeasurement: Measurement
        if let cachedMeasurement = cache.measurement,
           cachedMeasurement.size.width == bounds.width,
           cachedMeasurement.division == division {
            resolvedMeasurement = cachedMeasurement
        } else {
            resolvedMeasurement = measurement(for: bounds.width, subviews: subviews)
            cache.measurement = resolvedMeasurement
        }
        var rowOffsets = [CGFloat](repeating: bounds.minY, count: resolvedMeasurement.rowHeights.count)
        for row in rowOffsets.indices.dropFirst() {
            rowOffsets[row] = rowOffsets[row - 1] + resolvedMeasurement.rowHeights[row - 1] + spacing
        }

        for item in resolvedMeasurement.items {
            let width = resolvedMeasurement.width(for: item)
            let x = bounds.minX + resolvedMeasurement.columns[item.column].minX
            subviews[item.index].place(
                at: CGPoint(x: x, y: rowOffsets[item.row]),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: width, height: resolvedMeasurement.rowHeights[item.row])
            )
        }
    }

    private func measurement(for proposedWidth: CGFloat?, subviews: Subviews) -> Measurement {
        let availableWidth = resolvedWidth(proposedWidth)
        let columns = StatsGridLayoutPolicy.columns(
            for: availableWidth,
            minimumColumnWidth: minimumColumnWidth,
            spacing: spacing,
            division: division
        )
        let columnCount = columns.count
        var items: [Item] = []
        var rowHeights: [CGFloat] = []
        var row = 0
        var column = 0

        for index in subviews.indices {
            let requestedSpan = preferredColumnSpans.indices.contains(index)
                ? preferredColumnSpans[index]
                : 1
            let columnSpan = requestedSpan > 1 && columnCount >= 3 ? 2 : 1

            if column + columnSpan > columnCount {
                row += 1
                column = 0
            }
            if row == rowHeights.count {
                rowHeights.append(0)
            }

            let itemWidth = columns[column + columnSpan - 1].maxX - columns[column].minX
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: itemWidth, height: nil))
            rowHeights[row] = max(rowHeights[row], size.height)
            items.append(Item(index: index, row: row, column: column, columnSpan: columnSpan))

            column += columnSpan
            if column == columnCount {
                row += 1
                column = 0
            }
        }

        let totalHeight = rowHeights.reduce(0, +)
            + CGFloat(max(0, rowHeights.count - 1)) * spacing
        return Measurement(
            size: CGSize(width: availableWidth, height: totalHeight),
            division: division,
            columns: columns,
            items: items,
            rowHeights: rowHeights
        )
    }

    private func resolvedWidth(_ proposedWidth: CGFloat?) -> CGFloat {
        guard let proposedWidth, proposedWidth.isFinite else {
            return StatsGridLayoutPolicy.minimumGridWidth(
                for: 1,
                minimumColumnWidth: minimumColumnWidth,
                spacing: spacing
            )
        }
        return max(0, proposedWidth)
    }

    struct Item {
        let index: Int
        let row: Int
        let column: Int
        let columnSpan: Int
    }

    struct Cache {
        var measurement: Measurement?
    }

    struct Measurement {
        let size: CGSize
        let division: ClosedRange<CGFloat>?
        let columns: [CGRect]
        let items: [Item]
        let rowHeights: [CGFloat]
        func width(for item: Item) -> CGFloat {
            columns[item.column + item.columnSpan - 1].maxX - columns[item.column].minX
        }
    }
}
