#if os(iOS)
import SwiftUI

nonisolated enum TerminalFloatingControlLayout {
    nonisolated struct Position: Equatable, Sendable {
        let horizontalFraction: Double
        let verticalFraction: Double
    }

    nonisolated struct Placement: Equatable, Sendable {
        let frame: CGRect
        let mainCenter: CGPoint
        let secondaryCenters: [CGPoint]

        var frameCenter: CGPoint {
            CGPoint(x: frame.midX, y: frame.midY)
        }

        func localCenter(for center: CGPoint) -> CGPoint {
            CGPoint(x: center.x - frame.minX, y: center.y - frame.minY)
        }
    }

    nonisolated enum EdgeHandleRelease: Equatable, Sendable {
        case hidden(verticalFraction: Double)
        case visible(Position)
    }

    static let compactButtonSize: CGFloat = 44
    static let radialMainButtonSize: CGFloat = 68
    static let radialSecondaryButtonSize: CGFloat = 44
    static let radialOrbitRadius: CGFloat = 70
    static let buttonSpacing: CGFloat = 8
    static let controlEdgeMargin: CGFloat = 24
    static let safeMargin: CGFloat = 12
    static let edgeHandleSize = CGSize(width: 44, height: 52)
    static let edgeHandleVisualSize = CGSize(width: 32, height: 48)
    static let edgeHideActivationInset: CGFloat = 8
    static let voiceStatusMaximumWidth: CGFloat = 300
    static let voiceStatusEstimatedHeight: CGFloat = 112
    static let voiceStatusGap: CGFloat = 12

    static let maximumLayoutDimension: CGFloat = 1_000_000

    enum VerticalSide {
        case top
        case bottom
    }

    enum RadialRegion {
        case center
        case horizontal(TerminalFloatingControlPreferences.HiddenSide)
        case vertical(VerticalSide)
        case corner(TerminalFloatingControlPreferences.HiddenSide, VerticalSide)
    }

    static func mainButtonSize(
        for style: TerminalFloatingControlPreferences.ActiveStyle
    ) -> CGFloat {
        switch style {
        case .compact:
            compactButtonSize
        case .radial:
            radialMainButtonSize
        }
    }

    static func anchorBounds(
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets,
        mainButtonSize: CGFloat
    ) -> CGRect {
        let primaryInsets = EdgeInsets(
            top: safeAreaInsets.top,
            leading: safeAreaInsets.leading,
            bottom: 0,
            trailing: safeAreaInsets.trailing
        )
        return centerBounds(
            containerSize: containerSize,
            safeAreaInsets: primaryInsets,
            itemSize: CGSize(width: mainButtonSize, height: mainButtonSize),
            margin: controlEdgeMargin
        )
    }

    static func placement(
        for style: TerminalFloatingControlPreferences.ActiveStyle,
        anchorCenter: CGPoint,
        secondaryActionCount: Int,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> Placement {
        let count = min(
            max(secondaryActionCount, 0),
            style.maximumSecondaryActionCount
        )
        let secondaryCenters: [CGPoint]
        let mainSize = mainButtonSize(for: style)

        switch style {
        case .compact:
            secondaryCenters = compactSecondaryCenters(
                anchorCenter: anchorCenter,
                count: count,
                containerSize: containerSize,
                safeAreaInsets: safeAreaInsets
            )
        case .radial:
            secondaryCenters = radialSecondaryCenters(
                anchorCenter: anchorCenter,
                count: count,
                containerSize: containerSize,
                safeAreaInsets: safeAreaInsets
            )
        }

        return Placement(
            frame: contentFrame(
                mainCenter: anchorCenter,
                mainSize: mainSize,
                secondaryCenters: secondaryCenters,
                secondarySize: radialSecondaryButtonSize
            ),
            mainCenter: anchorCenter,
            secondaryCenters: secondaryCenters
        )
    }

    static func previewAnchor(
        for style: TerminalFloatingControlPreferences.ActiveStyle,
        preferredCenter: CGPoint,
        secondaryActionCount: Int,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> CGPoint {
        let bounds = anchorBounds(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets,
            mainButtonSize: mainButtonSize(for: style)
        )
        let preferredCenter = clampedCenter(preferredCenter, in: bounds)
        guard style == .compact else { return preferredCenter }

        let count = min(
            max(secondaryActionCount, 0),
            style.maximumSecondaryActionCount
        )
        guard count > 0 else { return preferredCenter }

        let actionBounds = secondaryActionBounds(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        let requiredDistance = CGFloat(count) * (compactButtonSize + buttonSpacing)
        let belowMaximum = actionBounds.maxY - requiredDistance
        let aboveMinimum = actionBounds.minY + requiredDistance
        let belowY = belowMaximum >= actionBounds.minY
            ? min(preferredCenter.y, belowMaximum)
            : nil
        let aboveY = aboveMinimum <= actionBounds.maxY
            ? max(preferredCenter.y, aboveMinimum)
            : nil

        let fittedY: CGFloat
        switch (belowY, aboveY) {
        case (.some(let belowY), .some(let aboveY)):
            fittedY = abs(preferredCenter.y - belowY)
                <= abs(preferredCenter.y - aboveY)
                ? belowY
                : aboveY
        case (.some(let belowY), .none):
            fittedY = belowY
        case (.none, .some(let aboveY)):
            fittedY = aboveY
        case (.none, .none):
            return preferredCenter
        }

        return clampedCenter(
            CGPoint(x: preferredCenter.x, y: fittedY),
            in: bounds
        )
    }

    static func center(
        horizontalFraction: Double,
        verticalFraction: Double,
        in bounds: CGRect
    ) -> CGPoint {
        CGPoint(
            x: bounds.minX
                + bounds.width * CGFloat(normalizedFraction(
                    horizontalFraction,
                    fallback: TerminalFloatingControlPreferences.defaultHorizontalFraction
                )),
            y: bounds.minY
                + bounds.height * CGFloat(normalizedFraction(
                    verticalFraction,
                    fallback: TerminalFloatingControlPreferences.defaultVerticalFraction
                ))
        )
    }

    static func clampedCenter(_ center: CGPoint, in bounds: CGRect) -> CGPoint {
        CGPoint(
            x: clampedCoordinate(center.x, in: bounds.minX ... bounds.maxX),
            y: clampedCoordinate(center.y, in: bounds.minY ... bounds.maxY)
        )
    }

    static func edgeDragCenter(
        _ center: CGPoint,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets,
        anchorBounds: CGRect
    ) -> CGPoint {
        let visibleFrame = visibleFrame(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        return CGPoint(
            x: clampedCoordinate(center.x, in: visibleFrame.minX ... visibleFrame.maxX),
            y: clampedCoordinate(center.y, in: anchorBounds.minY ... anchorBounds.maxY)
        )
    }

    static func hiddenSide(
        for center: CGPoint,
        predictedEndCenter: CGPoint? = nil,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> TerminalFloatingControlPreferences.HiddenSide? {
        guard center.x.isFinite else { return nil }
        let visibleFrame = visibleFrame(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets
        )
        if center.x <= visibleFrame.minX + edgeHideActivationInset {
            return .left
        }
        if center.x >= visibleFrame.maxX - edgeHideActivationInset {
            return .right
        }

        guard let predictedEndCenter, predictedEndCenter.x.isFinite else {
            return nil
        }
        let leftActivationX = visibleFrame.minX + edgeHideActivationInset
        if center.x <= leftActivationX + edgeHandleSize.width,
           predictedEndCenter.x < center.x,
           predictedEndCenter.x <= leftActivationX {
            return .left
        }
        let rightActivationX = visibleFrame.maxX - edgeHideActivationInset
        if center.x >= rightActivationX - edgeHandleSize.width,
           predictedEndCenter.x > center.x,
           predictedEndCenter.x >= rightActivationX {
            return .right
        }
        return nil
    }
}
#endif
