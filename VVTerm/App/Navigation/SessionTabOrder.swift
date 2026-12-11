import CoreGraphics
import Foundation

/// Pure vertical live-drag reorder geometry for macOS sidebar tab capsules.
nonisolated enum SessionTabLiveReorderPolicy {
    static let rowHeight: CGFloat = 32
    static let rowSpacing: CGFloat = 2
    static var rowStride: CGFloat { rowHeight + rowSpacing }
    static let overscrollMargin: CGFloat = 4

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
        guard let saved = idsByServer[serverID.uuidString], !saved.isEmpty else {
            return SessionListEntry.ordered(entries)
        }
        let ranks = Dictionary(saved.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return entries.sorted { lhs, rhs in
            let leftRank = ranks[lhs.id.tabID] ?? Int.max
            let rightRank = ranks[rhs.id.tabID] ?? Int.max
            if leftRank != rightRank { return leftRank < rightRank }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id.tabID.uuidString < rhs.id.tabID.uuidString
        }
    }

    /// Reorder a single tab within its server's visible sidebar tabs.
    @MainActor
    mutating func move(
        _ sourceTabID: UUID,
        to targetTabID: UUID,
        in entries: [SessionListEntry],
        for serverID: UUID
    ) -> Bool {
        let current = ordered(entries, for: serverID).map(\.id.tabID)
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
