import SwiftUI

struct SessionListRow: View {
    static let groupedMinimumHeight: CGFloat = 50

    private static let tabColors: [Color] = [
        .fromHex("#626AB5"), // Indigo
        .fromHex("#408486"), // Teal
        .fromHex("#95658D"), // Plum
        .fromHex("#507DA9"), // Denim
        .fromHex("#AB677C"), // Rose
        .fromHex("#547C71"), // Eucalyptus
        .fromHex("#8275A6"), // Lavender
        .fromHex("#63788A"), // Slate
    ]

    let entry: SessionListEntry
    let isSelected: Bool

    #if os(macOS)
    @ScaledMetric(relativeTo: .body) private var iconHeight = 18
    private static let iconSpacing: CGFloat = 6
    #else
    @ScaledMetric(relativeTo: .body) private var iconHeight = 27
    private static let iconSpacing: CGFloat = 10
    #endif
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pixelLength) private var pixelLength
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        HStack(spacing: Self.iconSpacing) {
            sessionIcon
            Text(entry.title)
                #if os(iOS)
                .foregroundStyle(.primary)
                #endif
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            #if os(iOS)
            if isSelected { Image(systemName: "checkmark").font(.caption).foregroundStyle(.tint) }
            #endif
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(accessibilityStatus))
    }

    private var sessionIcon: some View {
        let files = entry.id.view == .files
        let rimWidth = iconHeight * 0.09
        let tile = RoundedRectangle(cornerRadius: iconHeight * 0.28, style: .continuous)
        let faceRadius = iconHeight * 0.28 - rimWidth
        return ZStack {
            RoundedRectangle(cornerRadius: faceRadius, style: .continuous)
                .fill(tabTint.opacity(0.45))
                .adaptiveGlassTintRect(tabTint.opacity(0.7), cornerRadius: faceRadius)
                .padding(rimWidth)
            #if os(macOS)
            tile.strokeBorder(.primary.opacity(0.22), lineWidth: rimWidth)
            #else
            tile.strokeBorder(.white, lineWidth: rimWidth)
            #endif
            tile.strokeBorder(.black.opacity(colorScheme == .light ? 0.28 : 1), lineWidth: pixelLength)
            Group {
                if files {
                    Image(systemName: "folder.fill")
                        .font(.system(size: iconHeight * 0.52, weight: .medium))
                } else {
                    Text(verbatim: ">_")
                        .font(.system(size: iconHeight * 0.52, weight: .semibold, design: .monospaced))
                }
            }
            .foregroundStyle(.white)
        }
        .frame(width: iconHeight * 1.25, height: iconHeight)
        .shadow(color: .black.opacity(0.14), radius: 0.5, y: 0.4)
        .overlay(alignment: .topTrailing) {
            statusBadge
                .padding([.top, .trailing], -iconHeight * 0.07)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var tabTint: Color {
        // Use the saved tab ID so closing or moving another tab cannot change this color.
        Self.tabColors[Int(entry.id.tabID.uuid.15) % Self.tabColors.count]
    }

    private var statusBadge: some View {
        let indicator = entry.statusIndicator
        let diameter = iconHeight * 0.40
        let rimWidth = diameter * 0.19
        return ZStack {
            Circle().fill(indicator.color.opacity(0.45))
                .adaptiveGlassTint(indicator.color.opacity(0.8))
                .padding(rimWidth)
            Circle().strokeBorder(.white, lineWidth: rimWidth)
            Circle().strokeBorder(.black.opacity(0.15), lineWidth: 0.5)
            if differentiateWithoutColor {
                Image(systemName: indicator.symbol)
                    .font(.system(size: diameter * 0.59, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: diameter, height: diameter)
    }

    private var accessibilityStatus: String {
        guard entry.panes.count > 1 else { return entry.statusLabel }
        return [entry.statusLabel, LocalizedFormat.string("%lld panes", entry.panes.count)].joined(separator: ", ")
    }
}

private extension SessionConnectionStatus.Indicator {
    var color: Color {
        switch self {
        case .connected: .green
        case .ready: .blue
        case .disconnected: .gray
        case .busy: .orange
        case .failed: .red
        }
    }

    var symbol: String {
        switch self {
        case .connected: "checkmark"
        case .ready: "arrow.right"
        case .disconnected: "minus"
        case .busy: "clock"
        case .failed: "exclamationmark"
        }
    }
}
