import SwiftUI

struct ProUpgradePresentationModifier: ViewModifier {
    @Binding var isPresented: Bool
    let source: PaywallSource
    @EnvironmentObject var storeManager: StoreManager
    @EnvironmentObject var serverManager: ServerManager

    func body(content: Content) -> some View {
        platformBody(content: content)
    }
}

// MARK: - Source Copy

extension PaywallSource {
    var paywallTitle: String {
        switch self {
        case .general, .settings, .sidebarBanner:
            return String(localized: "Upgrade to Pro")
        case .serverLimit:
            return String(localized: "Unlock unlimited servers")
        case .workspaceLimit:
            return String(localized: "Unlock unlimited workspaces")
        case .tabLimit:
            return String(localized: "Unlock simultaneous connections")
        case .fileTabLimit:
            return String(localized: "Unlock multiple file tabs")
        case .splitPane:
            return String(localized: "Unlock split panes")
        case .customEnvironment:
            return String(localized: "Unlock custom environments")
        case .snippetLimit:
            return String(localized: "Unlock unlimited custom actions")
        case .welcome:
            return String(localized: "VVTerm Pro")
        case .dockerStats:
            return String(localized: "Unlock Docker monitoring")
        }
    }

    var paywallSubtitle: String {
        switch self {
        case .general, .settings, .sidebarBanner, .welcome:
            return String(localized: "Connect everywhere, without limits.")
        case .serverLimit:
            return String(localized: "Pro removes every limit on servers, tabs, and workspaces.")
        case .workspaceLimit:
            return String(localized: "Pro removes every limit on workspaces, servers, and tabs.")
        case .tabLimit:
            return String(localized: "Run all your servers side by side.")
        case .fileTabLimit:
            return String(localized: "Browse files on all your servers at once.")
        case .splitPane:
            return String(localized: "Split your terminal into multiple panes.")
        case .customEnvironment:
            return String(localized: "Organize servers with your own environments.")
        case .snippetLimit:
            return String(localized: "Keep every command one tap away.")
        case .dockerStats:
            return String(localized: "Track containers, health, CPU, memory, and network from Stats.")
        }
    }
}

// MARK: - Plans

struct PlanSelectionCard: View {
    let presentation: ProPlanPresentation
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(presentation.plan.title)
                            .font(.headline)
                            .fontWeight(.semibold)

                        if let badge = presentation.plan.badge {
                            Text(badge)
                                .font(.caption2)
                                .fontWeight(.medium)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.quaternary, in: Capsule())
                        }
                    }

                    Text(presentation.priceLine)
                        .font(.body)
                        .foregroundStyle(.primary)

                    Text(presentation.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.45))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(isSelected ? Color.accentColor : cardStroke, lineWidth: isSelected ? 3 : 0.5)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.planAccessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var cardFill: Color {
        paywallCardFillColor
    }

    private var cardStroke: Color {
        paywallCardBorderColor
    }
}

// MARK: - Comparison Table

struct ComparisonFeature: Identifiable {
    let icon: String
    let title: String
    let free: ComparisonValue
    let pro: ComparisonValue

    var id: String { title }
}

enum ComparisonValue {
    case included(accessibilityLabel: String)
    case number(String)
    case notIncluded(accessibilityLabel: String)
    case text(String, emphasized: Bool)
    case unlimited(accessibilityLabel: String)
}

struct ComparisonTable: View {
    let rows: [ComparisonFeature]

    var body: some View {
        VStack(spacing: 0) {
            ComparisonTableRow(isHeader: true) {
                ComparisonHeaderCell(title: String(localized: "Feature"), alignment: .leading)
            } free: {
                ComparisonHeaderCell(title: String(localized: "Free"), alignment: .center)
            } pro: {
                ComparisonHeaderCell(title: String(localized: "Pro"), alignment: .center)
            }

            separator

            ForEach(rows) { row in
                ComparisonTableRow {
                    ComparisonFeatureCell(feature: row)
                } free: {
                    ComparisonValueCell(value: row.free)
                } pro: {
                    ComparisonValueCell(value: row.pro)
                }

                if row.id != rows.last?.id {
                    separator
                }
            }
        }
        .accessibilityIdentifier("vvterm.pro.comparison")
        .overlay {
            GeometryReader { proxy in
                Path { path in
                    let featureBoundary = proxy.size.width - (ComparisonTableLayout.valueColumnWidth * 2)
                    let proBoundary = proxy.size.width - ComparisonTableLayout.valueColumnWidth

                    path.move(to: CGPoint(x: featureBoundary, y: 0))
                    path.addLine(to: CGPoint(x: featureBoundary, y: proxy.size.height))
                    path.move(to: CGPoint(x: proBoundary, y: 0))
                    path.addLine(to: CGPoint(x: proBoundary, y: proxy.size.height))
                }
                .stroke(paywallTableGridColor, lineWidth: 0.5)
            }
            .allowsHitTesting(false)
        }
    }

    private var separator: some View {
        Rectangle()
            .fill(paywallTableGridColor)
            .frame(height: 0.5)
    }
}

private struct ComparisonTableRow<Feature: View, Free: View, Pro: View>: View {
    var isHeader = false
    @ViewBuilder let feature: Feature
    @ViewBuilder let free: Free
    @ViewBuilder let pro: Pro

    var body: some View {
        HStack(spacing: 0) {
            feature
                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, verticalPadding)

            free
                .frame(width: ComparisonTableLayout.valueColumnWidth, alignment: .center)
                .frame(minHeight: rowHeight, alignment: .center)
                .padding(.vertical, verticalPadding)

            pro
                .frame(width: ComparisonTableLayout.valueColumnWidth, alignment: .center)
                .frame(minHeight: rowHeight, alignment: .center)
                .padding(.vertical, verticalPadding)
        }
    }

    private var rowHeight: CGFloat {
        isHeader ? 20 : 20
    }

    private var verticalPadding: CGFloat {
        isHeader ? 6 : 4
    }

}

private enum ComparisonTableLayout {
    static let valueColumnWidth: CGFloat = 68
}

private struct ComparisonFeatureCell: View {
    let feature: ComparisonFeature

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: feature.icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 15)

            Text(feature.title)
                .font(.caption)
                .fontWeight(.medium)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ComparisonHeaderCell: View {
    let title: String
    let alignment: Alignment

    var body: some View {
        Text(title)
            .font(.caption)
            .fontWeight(.semibold)
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .frame(maxWidth: .infinity, alignment: alignment)
    }
}

private struct ComparisonValueCell: View {
    let value: ComparisonValue

    var body: some View {
        Group {
            switch value {
            case .included(let accessibilityLabel):
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tint)
                    .accessibilityLabel(accessibilityLabel)

            case .number(let text):
                Text(text)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

            case .notIncluded(let accessibilityLabel):
                Text(verbatim: "-")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel(accessibilityLabel)

            case .text(let text, let emphasized):
                Text(text)
                    .font(.caption2)
                    .fontWeight(emphasized ? .semibold : .regular)
                    .foregroundStyle(emphasized ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

            case .unlimited(let accessibilityLabel):
                Image(systemName: "infinity")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                    .accessibilityLabel(accessibilityLabel)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

// MARK: - Native Card

struct NativeSectionCard<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        content
            .padding(padding)
            .background(
                shape.fill(cardFill)
            )
            .clipShape(shape)
            .overlay(
                shape.stroke(cardStroke, lineWidth: 0.5)
            )
    }

    private var cardFill: Color {
        paywallCardFillColor
    }

    private var cardStroke: Color {
        paywallCardBorderColor
    }
}
