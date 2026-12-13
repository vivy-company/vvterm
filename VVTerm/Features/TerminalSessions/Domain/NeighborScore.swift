import Foundation

nonisolated struct NeighborScore: Comparable, Sendable {
    let primaryGap: Double
    let perpendicularGap: Double
    let perpendicularCenterDistance: Double
    let primaryCenterDistance: Double
    let order: Int

    init?(
        source: PaneFrame,
        candidate: PaneFrame,
        direction: TerminalSplitFocusDirection,
        order: Int
    ) {
        switch direction {
        case .above:
            guard candidate.maxY <= source.minY else { return nil }
            primaryGap = max(0, source.minY - candidate.maxY)
            perpendicularGap = Self.intervalGap(
                source.minX...source.maxX,
                candidate.minX...candidate.maxX
            )
            perpendicularCenterDistance = abs(source.midX - candidate.midX)
            primaryCenterDistance = source.midY - candidate.midY
        case .below:
            guard candidate.minY >= source.maxY else { return nil }
            primaryGap = max(0, candidate.minY - source.maxY)
            perpendicularGap = Self.intervalGap(
                source.minX...source.maxX,
                candidate.minX...candidate.maxX
            )
            perpendicularCenterDistance = abs(source.midX - candidate.midX)
            primaryCenterDistance = candidate.midY - source.midY
        case .left:
            guard candidate.maxX <= source.minX else { return nil }
            primaryGap = max(0, source.minX - candidate.maxX)
            perpendicularGap = Self.intervalGap(
                source.minY...source.maxY,
                candidate.minY...candidate.maxY
            )
            perpendicularCenterDistance = abs(source.midY - candidate.midY)
            primaryCenterDistance = source.midX - candidate.midX
        case .right:
            guard candidate.minX >= source.maxX else { return nil }
            primaryGap = max(0, candidate.minX - source.maxX)
            perpendicularGap = Self.intervalGap(
                source.minY...source.maxY,
                candidate.minY...candidate.maxY
            )
            perpendicularCenterDistance = abs(source.midY - candidate.midY)
            primaryCenterDistance = candidate.midX - source.midX
        }
        self.order = order
    }

    static func < (lhs: NeighborScore, rhs: NeighborScore) -> Bool {
        if lhs.primaryGap != rhs.primaryGap { return lhs.primaryGap < rhs.primaryGap }
        if lhs.perpendicularGap != rhs.perpendicularGap { return lhs.perpendicularGap < rhs.perpendicularGap }
        if lhs.perpendicularCenterDistance != rhs.perpendicularCenterDistance {
            return lhs.perpendicularCenterDistance < rhs.perpendicularCenterDistance
        }
        if lhs.primaryCenterDistance != rhs.primaryCenterDistance {
            return lhs.primaryCenterDistance < rhs.primaryCenterDistance
        }
        return lhs.order < rhs.order
    }

    private static func intervalGap(
        _ lhs: ClosedRange<Double>,
        _ rhs: ClosedRange<Double>
    ) -> Double {
        if lhs.overlaps(rhs) { return 0 }
        return lhs.upperBound < rhs.lowerBound
            ? rhs.lowerBound - lhs.upperBound
            : lhs.lowerBound - rhs.upperBound
    }
}
