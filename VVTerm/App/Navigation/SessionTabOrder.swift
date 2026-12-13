import CoreGraphics
import Foundation

/// Pure vertical live-drag reorder geometry for macOS sidebar tab capsules.
nonisolated enum SessionTabLiveReorderPolicy {
    static let rowHeight: CGFloat = 32
    static let rowSpacing: CGFloat = 2
    static var rowStride: CGFloat { rowHeight + rowSpacing }
    static let overscrollMargin: CGFloat = 4

    static func rowIndex(at y: CGFloat, count: Int) -> Int? {
        guard y.isFinite, y >= 0,
              let index = Int(exactly: (y / rowStride).rounded(.down)),
              index < count, y - CGFloat(index) * rowStride < rowHeight else { return nil }
        return index
    }

    static func resolve(
        pointerY: CGFloat,
        grabOffsetInRow: CGFloat,
        currentIndex: Int,
        count: Int
    ) -> (targetIndex: Int, visualOffsetY: CGFloat) {
        guard count > 1,
              currentIndex >= 0,
              currentIndex < count,
              pointerY.isFinite,
              grabOffsetInRow.isFinite else {
            let clamped = count > 0 ? min(max(currentIndex, 0), count - 1) : 0
            return (clamped, 0)
        }

        let maxTopY = CGFloat(count - 1) * rowStride
        let desiredTopY = min(
            max(pointerY - grabOffsetInRow, -overscrollMargin),
            maxTopY + overscrollMargin
        )
        let clampedForSlot = min(max(desiredTopY, 0), maxTopY)
        let rawSlot = Int(((clampedForSlot + rowStride / 2) / rowStride).rounded(.down))
        let targetIndex = min(max(rawSlot, 0), count - 1)
        let visualOffsetY = desiredTopY - CGFloat(targetIndex) * rowStride
        return (targetIndex, visualOffsetY)
    }
}

/// Pure variable-height vertical live-drag reorder geometry for macOS server sections.
nonisolated enum ServerGroupLiveReorderPolicy {
    static let sectionSpacing: CGFloat = 4
    static let overscrollMargin: CGFloat = 6

    static func minYs(
        heights: [CGFloat],
        spacing: CGFloat = sectionSpacing
    ) -> [CGFloat] {
        var result: [CGFloat] = []
        result.reserveCapacity(heights.count)
        var cursor: CGFloat = 0
        for height in heights {
            result.append(cursor)
            let safeHeight = height.isFinite ? max(height, 0) : 0
            cursor += safeHeight + spacing
        }
        return result
    }

    /// Resolves the target index and continuous visual offset for a dragged server section.
    /// Uses asymmetric leading-edge midpoint crossing so unequal heights never ping-pong.
    static func resolve(
        pointerY: CGFloat,
        grabOffsetInSection: CGFloat,
        currentIndex: Int,
        heights: [CGFloat],
        spacing: CGFloat = sectionSpacing
    ) -> (targetIndex: Int, visualOffsetY: CGFloat) {
        let count = heights.count
        guard count > 1,
              currentIndex >= 0,
              currentIndex < count,
              pointerY.isFinite,
              grabOffsetInSection.isFinite else {
            let clamped = count > 0 ? min(max(currentIndex, 0), count - 1) : 0
            return (clamped, 0)
        }

        let safeHeights = heights.map { $0.isFinite ? max($0, 1) : 1 }
        let draggedHeight = safeHeights[currentIndex]
        let totalHeight = safeHeights.reduce(0, +) + CGFloat(count - 1) * spacing
        let maxTopY = max(totalHeight - draggedHeight, 0)
        let desiredTopY = min(
            max(pointerY - grabOffsetInSection, -overscrollMargin),
            maxTopY + overscrollMargin
        )

        let origins = minYs(heights: safeHeights, spacing: spacing)
        let currentMinY = origins[currentIndex]
        var targetIndex = currentIndex

        if desiredTopY > currentMinY {
            let draggedBottomY = desiredTopY + draggedHeight
            while targetIndex + 1 < count {
                let nextIndex = targetIndex + 1
                let nextMidY = origins[nextIndex] + safeHeights[nextIndex] / 2
                if draggedBottomY > nextMidY {
                    targetIndex = nextIndex
                } else {
                    break
                }
            }
        } else if desiredTopY < currentMinY {
            while targetIndex > 0 {
                let prevIndex = targetIndex - 1
                let prevMidY = origins[prevIndex] + safeHeights[prevIndex] / 2
                if desiredTopY < prevMidY {
                    targetIndex = prevIndex
                } else {
                    break
                }
            }
        }

        var reorderedHeights = safeHeights
        if targetIndex != currentIndex {
            let moved = reorderedHeights.remove(at: currentIndex)
            reorderedHeights.insert(moved, at: targetIndex)
        }
        let targetOrigins = minYs(heights: reorderedHeights, spacing: spacing)
        let visualOffsetY = desiredTopY - targetOrigins[targetIndex]
        return (targetIndex, visualOffsetY)
    }
}

/// Persisted per-server display order for sidebar tabs (Terminal, Files, Stats).
/// Unranked tabs follow the saved order chronologically.
nonisolated struct SessionTabOrder: RawRepresentable, Equatable, Sendable {
    static let defaultsKey = "sessionTabOrder"

    private var idsByServer: [String: [UUID]] = [:]

    init() {}

    init(rawValue: String) {
        guard let data = rawValue.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: [UUID]].self, from: data) else {
            idsByServer = [:]
            return
        }
        idsByServer = decoded
    }

    var rawValue: String {
        guard let data = try? JSONEncoder().encode(idsByServer),
              let string = String(data: data, encoding: .utf8) else {
            return ""
        }
        return string
    }

    @MainActor
    func ordered(_ entries: [SessionListEntry], for serverID: UUID) -> [SessionListEntry] {
        ordered(entries, for: serverID) { ($0.id.tabID, $0.createdAt) }
    }

    @MainActor
    func ordered<T>(_ items: [T], for serverID: UUID, key: (T) -> (id: UUID, createdAt: Date)) -> [T] {
        guard items.count > 1 else { return items }
        let saved = idsByServer[serverID.uuidString] ?? []
        let ranks = Dictionary(saved.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return items.sorted {
            let lhs = key($0), rhs = key($1)
            let leftRank = ranks[lhs.id] ?? Int.max
            let rightRank = ranks[rhs.id] ?? Int.max
            if leftRank != rightRank { return leftRank < rightRank }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    enum FileGroup: CaseIterable {
        case others, above, below

        var title: String {
            switch self {
            case .others: String(localized: "Close Other Tabs")
            case .above: String(localized: "Close File Tabs Above")
            case .below: String(localized: "Close File Tabs Below")
            }
        }
    }

    @MainActor
    static func fileTabs(
        _ group: FileGroup, relativeTo target: SessionDestination, in ordered: [SessionDestination]
    ) -> [SessionDestination] {
        let files = ordered.filter { $0.serverID == target.serverID && $0.view == .files }
        guard let index = files.firstIndex(of: target) else { return [] }
        switch group {
        case .others: return files.filter { $0 != target }
        case .above: return Array(files[..<index])
        case .below: return Array(files[files.index(after: index)...])
        }
    }

    /// Reorder a single tab within its server's visible sidebar tabs.
    mutating func move(
        _ sourceTabID: UUID,
        to targetTabID: UUID,
        orderedIDs current: [UUID],
        for serverID: UUID
    ) -> Bool {
        guard let from = current.firstIndex(of: sourceTabID),
              let to = current.firstIndex(of: targetTabID),
              from != to else {
            return false
        }

        var updated = current
        let moved = updated.remove(at: from)
        updated.insert(moved, at: to)
        guard updated != current else { return false }
        idsByServer[serverID.uuidString] = updated
        return true
    }

    /// Reorder one or more tabs before a target tab (or to the end when target is nil).
    @MainActor
    mutating func move(
        _ sources: [SessionDestination],
        before target: SessionDestination?,
        in entries: [SessionListEntry],
        for serverID: UUID
    ) -> Bool {
        let sourceIDs = sources.filter { $0.serverID == serverID }.map(\.tabID)
        guard !sourceIDs.isEmpty else { return false }
        let current = ordered(entries, for: serverID).map(\.id.tabID)
        let moving = Set(sourceIDs)
        guard moving.count == sourceIDs.count, moving.isSubset(of: current) else { return false }

        var remaining = current.filter { !moving.contains($0) }
        if let target {
            guard target.serverID == serverID,
                  let index = remaining.firstIndex(of: target.tabID) else {
                return false
            }
            remaining.insert(contentsOf: sourceIDs, at: index)
        } else {
            remaining.append(contentsOf: sourceIDs)
        }
        guard remaining != current else { return false }
        idsByServer[serverID.uuidString] = remaining
        return true
    }

    mutating func prune(serverID: UUID, keeping liveTabIDs: Set<UUID>) {
        let key = serverID.uuidString
        guard let existing = idsByServer[key] else { return }
        let filtered = existing.filter { liveTabIDs.contains($0) }
        if filtered.isEmpty {
            idsByServer.removeValue(forKey: key)
        } else if filtered != existing {
            idsByServer[key] = filtered
        }
    }
}
