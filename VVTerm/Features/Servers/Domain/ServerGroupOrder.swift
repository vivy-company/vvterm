import Foundation

/// A local display preference. Unranked servers follow the saved order by name.
nonisolated struct ServerGroupOrder: RawRepresentable, Equatable {
    private var ids: [UUID] = []

    init() {}

    init(rawValue: String) {
        ids = rawValue.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
    }

    var rawValue: String {
        ids.map(\.uuidString).joined(separator: ",")
    }

    func ordered(_ servers: [Server]) -> [Server] {
        let ranks = Dictionary(ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return servers.sorted {
            let left = ranks[$0.id] ?? Int.max
            let right = ranks[$1.id] ?? Int.max
            if left != right { return left < right }
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.id.uuidString < $1.id.uuidString : comparison == .orderedAscending
        }
    }

    /// Only visible servers in the source workspace exchange positions.
    mutating func move(_ source: UUID, to target: UUID, visible: [Server], all: [Server]) -> Bool {
        guard let workspace = visible.first(where: { $0.id == source })?.workspaceId else { return false }
        let sameWorkspace = ordered(visible.filter { $0.workspaceId == workspace }).map(\.id)
        guard let from = sameWorkspace.firstIndex(of: source), let to = sameWorkspace.firstIndex(of: target), from != to else { return false }
        let before = from < to ? sameWorkspace.dropFirst(to + 1).first : target
        return move([source], before: before, visible: visible, all: all)
    }

    mutating func move(_ sources: [UUID], before target: UUID?, visible: [Server], all: [Server]) -> Bool {
        guard let first = sources.first, let workspace = visible.first(where: { $0.id == first })?.workspaceId else { return false }
        let visibleIDs = Set(visible.filter { $0.workspaceId == workspace }.map(\.id))
        var order = ordered(all).map(\.id)
        let slots = order.indices.filter { visibleIDs.contains(order[$0]) }
        let current = slots.map { order[$0] }
        let moving = Set(sources)
        guard moving.count == sources.count, moving.isSubset(of: current) else { return false }
        var remaining = current.filter { !moving.contains($0) }
        if let target {
            guard let index = remaining.firstIndex(of: target) else { return false }
            remaining.insert(contentsOf: sources, at: index)
        } else {
            remaining.append(contentsOf: sources)
        }
        guard remaining != current else { return false }
        for (slot, id) in zip(slots, remaining) { order[slot] = id }
        ids = order
        return true
    }
}
