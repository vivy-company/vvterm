import SwiftUI

struct AppleCard<Content: View>: View {
    let style: StatsVisualStyle
    let minHeight: CGFloat?
    let content: () -> Content

    init(
        style: StatsVisualStyle,
        minHeight: CGFloat? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.style = style
        self.minHeight = minHeight
        self.content = content
    }

    var body: some View {
        content()
            .frame(maxWidth: .infinity, minHeight: minHeight, maxHeight: .infinity, alignment: .topLeading)
            .background(style.cardFill, in: RoundedRectangle(cornerRadius: style.cardCornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: style.cardCornerRadius, style: .continuous)
                    .stroke(style.cardStroke, lineWidth: 1)
            }
    }
}

struct StatsCustomizeButton: View {
    let style: StatsVisualStyle
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: "slider.horizontal.3")
                    .font(.subheadline.weight(.bold))
                Text(String(localized: "Customize"))
                    .font(.subheadline.weight(.bold))

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
            }
            .foregroundStyle(Color.accentColor)
            .lineLimit(1)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(StatsCardButtonStyle())
        .accessibilityLabel(Text("Customize Stats"))
    }
}

struct StatsCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .animation(.easeInOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct AppleMetricCard<Preview: View>: View {
    let icon: String
    let title: String
    let titleColor: Color
    let trailing: String
    let value: String
    let unit: String
    let footer: String
    let detailItems: [MetricDetailItem]
    let showsChevron: Bool
    let style: StatsVisualStyle
    let preview: () -> Preview

    init(
        icon: String,
        title: String,
        titleColor: Color,
        trailing: String,
        value: String,
        unit: String,
        footer: String,
        detailItems: [MetricDetailItem] = [],
        showsChevron: Bool = false,
        style: StatsVisualStyle,
        @ViewBuilder preview: @escaping () -> Preview
    ) {
        self.icon = icon
        self.title = title
        self.titleColor = titleColor
        self.trailing = trailing
        self.value = value
        self.unit = unit
        self.footer = footer
        self.detailItems = detailItems
        self.showsChevron = showsChevron
        self.style = style
        self.preview = preview
    }

    var body: some View {
        AppleCard(style: style, minHeight: style.metricMinHeight) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.headline.weight(.bold))
                    Text(title)
                        .font(.headline.weight(.bold))

                    Spacer()

                    Text(trailing)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(style.secondaryText)

                    if showsChevron {
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(style.secondaryText)
                    }
                }
                .foregroundStyle(titleColor)

                HStack(alignment: .bottom, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(value)
                                .font(.system(size: style.metricValueSize, weight: .bold, design: .rounded))
                                .foregroundStyle(style.primaryText)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.55)

                            if !unit.isEmpty {
                                Text(unit)
                                    .font(.title3.weight(.bold))
                                    .foregroundStyle(style.secondaryText)
                                    .lineLimit(1)
                            }
                        }

                        if !footer.isEmpty {
                            Text(footer)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(style.secondaryText)
                                .lineLimit(2)
                                .minimumScaleFactor(0.78)
                        }
                    }

                    Spacer(minLength: 8)

                    preview()
                        .frame(width: style.metricPreviewWidth, height: style.metricPreviewHeight)
                }

                if style.density == .detailed, !detailItems.isEmpty {
                    MetricDetailGrid(items: detailItems, style: style)
                }
            }
            .padding(style.cardPadding)
        }
    }
}
