#if os(iOS)
import SwiftUI

nonisolated extension TerminalFloatingControlLayout {
    static func normalizedPosition(for center: CGPoint, in bounds: CGRect) -> Position {
        let horizontalFraction = bounds.width > 0 && center.x.isFinite
            ? Double((center.x - bounds.minX) / bounds.width)
            : TerminalFloatingControlPreferences.defaultHorizontalFraction
        let verticalFraction = bounds.height > 0 && center.y.isFinite
            ? Double((center.y - bounds.minY) / bounds.height)
            : TerminalFloatingControlPreferences.defaultVerticalFraction
        return Position(
            horizontalFraction: normalizedFraction(
                horizontalFraction,
                fallback: TerminalFloatingControlPreferences.defaultHorizontalFraction
            ),
            verticalFraction: normalizedFraction(
                verticalFraction,
                fallback: TerminalFloatingControlPreferences.defaultVerticalFraction
            )
        )
    }

    static func edgeHandleCenter(
        for side: TerminalFloatingControlPreferences.HiddenSide,
        verticalFraction: Double,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> CGPoint {
        let bounds = edgeHandleBounds(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        let x = side == .left
            ? bounds.minX
            : bounds.maxX
        return CGPoint(
            x: x,
            y: bounds.minY
                + bounds.height
                * CGFloat(normalizedFraction(
                    verticalFraction,
                    fallback: TerminalFloatingControlPreferences.defaultVerticalFraction
                ))
        )
    }

    static func edgeHandleDragCenter(
        for side: TerminalFloatingControlPreferences.HiddenSide,
        verticalFraction: Double,
        translation: CGSize,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> CGPoint {
        let bounds = edgeHandleBounds(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        let start = edgeHandleCenter(
            for: side,
            verticalFraction: verticalFraction,
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        let horizontalRange = side == .left
            ? start.x ... bounds.maxX
            : bounds.minX ... start.x
        return CGPoint(
            x: clampedOffset(
                translation.width,
                from: start.x,
                in: horizontalRange
            ),
            y: clampedOffset(
                translation.height,
                from: start.y,
                in: bounds.minY ... bounds.maxY
            )
        )
    }

    static func edgeHandleRelease(
        for side: TerminalFloatingControlPreferences.HiddenSide,
        verticalFraction: Double,
        translation: CGSize,
        predictedEndTranslation: CGSize,
        style: TerminalFloatingControlPreferences.ActiveStyle,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> EdgeHandleRelease {
        let start = edgeHandleCenter(
            for: side,
            verticalFraction: verticalFraction,
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        let current = edgeHandleDragCenter(
            for: side,
            verticalFraction: verticalFraction,
            translation: translation,
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        let predicted = edgeHandleDragCenter(
            for: side,
            verticalFraction: verticalFraction,
            translation: predictedEndTranslation,
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        let currentInwardDistance = inwardDistance(
            from: start.x,
            to: current.x,
            side: side
        )
        let predictedInwardDistance = inwardDistance(
            from: start.x,
            to: predicted.x,
            side: side
        )

        guard max(currentInwardDistance, predictedInwardDistance)
                >= edgeHandleVisualSize.width else {
            let bounds = edgeHandleBounds(
                containerSize: containerSize,
                safeAreaInsets: safeAreaInsets
            )
            let verticalFraction = bounds.height > 0
                ? Double((current.y - bounds.minY) / bounds.height)
                : TerminalFloatingControlPreferences.defaultVerticalFraction
            return .hidden(
                verticalFraction: normalizedFraction(
                    verticalFraction,
                    fallback: TerminalFloatingControlPreferences.defaultVerticalFraction
                )
            )
        }

        let releaseX = predictedInwardDistance > currentInwardDistance
            ? predicted.x
            : current.x
        let mainBounds = anchorBounds(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets,
            mainButtonSize: mainButtonSize(for: style)
        )
        let anchor = clampedCenter(
            CGPoint(x: releaseX, y: current.y),
            in: mainBounds
        )
        return .visible(normalizedPosition(for: anchor, in: mainBounds))
    }

    static func voiceStatusWidth(
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> CGFloat {
        let visibleFrame = visibleFrame(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        return min(max(visibleFrame.width - safeMargin * 2, 0), voiceStatusMaximumWidth)
    }

    static func voiceStatusCenter(
        controlFrame: CGRect,
        panelWidth: CGFloat,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> CGPoint {
        let visibleFrame = visibleFrame(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        let horizontalBounds = axisBounds(
            minimum: visibleFrame.minX,
            maximum: visibleFrame.maxX,
            itemLength: panelWidth,
            margin: safeMargin
        )
        let verticalBounds = axisBounds(
            minimum: visibleFrame.minY,
            maximum: visibleFrame.maxY,
            itemLength: voiceStatusEstimatedHeight,
            margin: safeMargin
        )
        let above = controlFrame.minY
            - voiceStatusGap
            - voiceStatusEstimatedHeight / 2
        let below = controlFrame.maxY
            + voiceStatusGap
            + voiceStatusEstimatedHeight / 2
        let y = above >= verticalBounds.lowerBound
            ? clampedCoordinate(above, in: verticalBounds)
            : clampedCoordinate(below, in: verticalBounds)
        return CGPoint(
            x: clampedCoordinate(controlFrame.midX, in: horizontalBounds),
            y: y
        )
    }

    static func normalizedFraction(_ value: Double, fallback: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : fallback
    }

    static func compactSecondaryCenters(
        anchorCenter: CGPoint,
        count: Int,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> [CGPoint] {
        guard count > 0 else { return [] }
        let bounds = secondaryActionBounds(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        let step = compactButtonSize + buttonSpacing
        let requiredDistance = CGFloat(count) * step
        let spaceBelow = bounds.maxY - anchorCenter.y
        let spaceAbove = anchorCenter.y - bounds.minY
        let direction: CGFloat
        if spaceBelow >= requiredDistance {
            direction = 1
        } else if spaceAbove >= requiredDistance {
            direction = -1
        } else {
            direction = spaceBelow >= spaceAbove ? 1 : -1
        }

        return (0 ..< count).map { index in
            CGPoint(
                x: clampedCoordinate(anchorCenter.x, in: bounds.minX ... bounds.maxX),
                y: clampedCoordinate(
                    anchorCenter.y + direction * CGFloat(index + 1) * step,
                    in: bounds.minY ... bounds.maxY
                )
            )
        }
    }

    static func radialSecondaryCenters(
        anchorCenter: CGPoint,
        count: Int,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> [CGPoint] {
        guard count > 0 else { return [] }
        let bounds = secondaryActionBounds(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        let region = radialRegion(anchorCenter: anchorCenter, actionBounds: bounds)
        let actionAnchor = clampedCenter(anchorCenter, in: bounds)
        let offsets = radialOffsets(count: count, region: region)
        return offsets.map { offset in
            CGPoint(
                x: clampedCoordinate(
                    actionAnchor.x + offset.x,
                    in: bounds.minX ... bounds.maxX
                ),
                y: clampedCoordinate(
                    actionAnchor.y + offset.y,
                    in: bounds.minY ... bounds.maxY
                )
            )
        }
    }

    private static func radialRegion(
        anchorCenter: CGPoint,
        actionBounds: CGRect
    ) -> RadialRegion {
        let isNearLeft = anchorCenter.x - radialOrbitRadius < actionBounds.minX
        let isNearRight = anchorCenter.x + radialOrbitRadius > actionBounds.maxX
        let isNearTop = anchorCenter.y - radialOrbitRadius < actionBounds.minY
        let isNearBottom = anchorCenter.y + radialOrbitRadius > actionBounds.maxY

        let horizontalSide: TerminalFloatingControlPreferences.HiddenSide?
        if isNearLeft && isNearRight {
            horizontalSide = anchorCenter.x <= actionBounds.midX ? .left : .right
        } else if isNearLeft {
            horizontalSide = .left
        } else if isNearRight {
            horizontalSide = .right
        } else {
            horizontalSide = nil
        }

        let verticalSide: VerticalSide?
        if isNearTop && isNearBottom {
            verticalSide = anchorCenter.y <= actionBounds.midY ? .top : .bottom
        } else if isNearTop {
            verticalSide = .top
        } else if isNearBottom {
            verticalSide = .bottom
        } else {
            verticalSide = nil
        }

        switch (horizontalSide, verticalSide) {
        case (nil, nil):
            return .center
        case (.some(let side), nil):
            return .horizontal(side)
        case (nil, .some(let side)):
            return .vertical(side)
        case (.some(let horizontal), .some(let vertical)):
            return .corner(horizontal, vertical)
        }
    }
}
#endif
