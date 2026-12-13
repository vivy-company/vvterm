#if os(iOS)
import SwiftUI

nonisolated extension TerminalFloatingControlLayout {
    static func radialOffsets(count: Int, region: RadialRegion) -> [CGPoint] {
        switch region {
        case .center:
            return (0 ..< count).map { index in
                let angle = -CGFloat.pi / 2
                    + 2 * CGFloat.pi * CGFloat(index) / CGFloat(count)
                return CGPoint(
                    x: cos(angle) * radialOrbitRadius,
                    y: sin(angle) * radialOrbitRadius
                )
            }
        case .horizontal(let side):
            let angle: CGFloat = side == .left ? 0 : .pi
            return edgeFanOffsets(count: count).map { rotate($0, by: angle) }
        case .vertical(let side):
            let angle: CGFloat = side == .top ? .pi / 2 : -.pi / 2
            return edgeFanOffsets(count: count).map { rotate($0, by: angle) }
        case .corner(let horizontal, let vertical):
            let xScale: CGFloat = horizontal == .left ? 1 : -1
            let yScale: CGFloat = vertical == .top ? 1 : -1
            return cornerFanOffsets(count: count).map { offset in
                CGPoint(x: offset.x * xScale, y: offset.y * yScale)
            }
        }
    }

    private static func edgeFanOffsets(count: Int) -> [CGPoint] {
        let candidates = [
            CGPoint(x: 0, y: -70),
            CGPoint(x: 50, y: -50),
            CGPoint(x: 112, y: -44),
            CGPoint(x: 70, y: 0),
            CGPoint(x: 112, y: 44),
            CGPoint(x: 50, y: 50),
            CGPoint(x: 0, y: 70),
        ]
        return candidateIndices(for: count).map { candidates[$0] }
    }

    private static func cornerFanOffsets(count: Int) -> [CGPoint] {
        let candidates = [
            CGPoint(x: 0, y: 126),
            CGPoint(x: 0, y: 70),
            CGPoint(x: 56, y: 104),
            CGPoint(x: 50, y: 50),
            CGPoint(x: 104, y: 56),
            CGPoint(x: 70, y: 0),
            CGPoint(x: 126, y: 0),
        ]
        return candidateIndices(for: count).map { candidates[$0] }
    }

    private static func candidateIndices(for count: Int) -> [Int] {
        switch count {
        case 1: [3]
        case 2: [1, 5]
        case 3: [1, 3, 5]
        case 4: [0, 2, 4, 6]
        case 5: [0, 1, 3, 5, 6]
        case 6: [0, 1, 2, 4, 5, 6]
        default: Array(0 ..< 7)
        }
    }

    private static func rotate(_ point: CGPoint, by angle: CGFloat) -> CGPoint {
        CGPoint(
            x: point.x * cos(angle) - point.y * sin(angle),
            y: point.x * sin(angle) + point.y * cos(angle)
        )
    }

    static func contentFrame(
        mainCenter: CGPoint,
        mainSize: CGFloat,
        secondaryCenters: [CGPoint],
        secondarySize: CGFloat
    ) -> CGRect {
        var frame = CGRect(
            x: mainCenter.x - mainSize / 2,
            y: mainCenter.y - mainSize / 2,
            width: mainSize,
            height: mainSize
        )
        for center in secondaryCenters {
            frame = frame.union(
                CGRect(
                    x: center.x - secondarySize / 2,
                    y: center.y - secondarySize / 2,
                    width: secondarySize,
                    height: secondarySize
                )
            )
        }
        return frame
    }

    static func secondaryActionBounds(
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> CGRect {
        centerBounds(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets,
            itemSize: CGSize(
                width: radialSecondaryButtonSize,
                height: radialSecondaryButtonSize
            ),
            margin: safeMargin
        )
    }

    static func centerBounds(
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets,
        itemSize: CGSize,
        margin: CGFloat
    ) -> CGRect {
        let visibleFrame = visibleFrame(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        let horizontalBounds = axisBounds(
            minimum: visibleFrame.minX,
            maximum: visibleFrame.maxX,
            itemLength: itemSize.width,
            margin: margin
        )
        let verticalBounds = axisBounds(
            minimum: visibleFrame.minY,
            maximum: visibleFrame.maxY,
            itemLength: itemSize.height,
            margin: margin
        )
        return CGRect(
            x: horizontalBounds.lowerBound,
            y: verticalBounds.lowerBound,
            width: horizontalBounds.upperBound - horizontalBounds.lowerBound,
            height: verticalBounds.upperBound - verticalBounds.lowerBound
        )
    }

    static func edgeHandleBounds(
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> CGRect {
        let visibleFrame = visibleFrame(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        let horizontalBounds = axisBounds(
            minimum: visibleFrame.minX,
            maximum: visibleFrame.maxX,
            itemLength: edgeHandleSize.width,
            margin: 0
        )
        let verticalBounds = axisBounds(
            minimum: visibleFrame.minY,
            maximum: visibleFrame.maxY,
            itemLength: edgeHandleSize.height,
            margin: safeMargin
        )
        return CGRect(
            x: horizontalBounds.lowerBound,
            y: verticalBounds.lowerBound,
            width: horizontalBounds.upperBound - horizontalBounds.lowerBound,
            height: verticalBounds.upperBound - verticalBounds.lowerBound
        )
    }

    static func inwardDistance(
        from startX: CGFloat,
        to endX: CGFloat,
        side: TerminalFloatingControlPreferences.HiddenSide
    ) -> CGFloat {
        switch side {
        case .left:
            max(endX - startX, 0)
        case .right:
            max(startX - endX, 0)
        }
    }

    static func visibleFrame(
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> CGRect {
        let width = safeDimension(containerSize.width)
        let height = safeDimension(containerSize.height)
        let minimumX = min(safeDimension(safeAreaInsets.leading), width)
        let maximumX = max(
            minimumX,
            width - min(safeDimension(safeAreaInsets.trailing), width)
        )
        let minimumY = min(safeDimension(safeAreaInsets.top), height)
        let maximumY = max(
            minimumY,
            height - min(safeDimension(safeAreaInsets.bottom), height)
        )
        return CGRect(
            x: minimumX,
            y: minimumY,
            width: maximumX - minimumX,
            height: maximumY - minimumY
        )
    }

    static func axisBounds(
        minimum: CGFloat,
        maximum: CGFloat,
        itemLength: CGFloat,
        margin: CGFloat
    ) -> ClosedRange<CGFloat> {
        let midpoint = minimum + (maximum - minimum) / 2
        let halfLength = safeDimension(itemLength) / 2
        let safeMargin = safeDimension(margin)
        let lowerBound = minimum + halfLength + safeMargin
        let upperBound = maximum - halfLength - safeMargin
        guard lowerBound <= upperBound else { return midpoint ... midpoint }
        return lowerBound ... upperBound
    }

    static func clampedCoordinate(
        _ value: CGFloat,
        in range: ClosedRange<CGFloat>
    ) -> CGFloat {
        guard value.isFinite else {
            return range.lowerBound + (range.upperBound - range.lowerBound) / 2
        }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    static func clampedOffset(
        _ offset: CGFloat,
        from origin: CGFloat,
        in range: ClosedRange<CGFloat>
    ) -> CGFloat {
        guard offset.isFinite else {
            return clampedCoordinate(origin, in: range)
        }
        if offset <= range.lowerBound - origin {
            return range.lowerBound
        }
        if offset >= range.upperBound - origin {
            return range.upperBound
        }
        return origin + offset
    }

    private static func safeDimension(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), maximumLayoutDimension)
    }
}
#endif
