#if os(iOS)
import SwiftUI

extension WidgetMetric {
    var label: LocalizedStringKey {
        switch self {
        case .overview, .cpu: "CPU"
        case .memory: "RAM"
        case .gpu: "GPU"
        case .storage: "Storage"
        }
    }

    var icon: String {
        switch self {
        case .overview, .cpu: "cpu"
        case .memory: "memorychip"
        case .gpu: "display"
        case .storage: "internaldrive"
        }
    }

    var color: Color {
        switch self {
        case .overview, .cpu: .pink
        case .memory: .blue
        case .gpu: .purple
        case .storage: .orange
        }
    }
}

@available(iOS 17, *)
struct WidgetMetrics: View {
    let selection: WidgetMetric
    enum Layout { case stacked, compact, columns, detail }
    let history: [WidgetReading]
    let sample: WidgetReading
    let layout: Layout

    var body: some View {
        if selection == .overview {
            let stack = layout == .stacked || layout == .detail
                ? AnyLayout(VStackLayout(spacing: 5))
                : AnyLayout(HStackLayout(spacing: 16))
            stack {
                chart(.cpu, value: sample.cpu)
                chart(.memory, value: sample.memory)
            }
        } else if let value = selection.value(in: sample) {
            chart(selection, value: value)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Label(selection.label, systemImage: selection.icon)
                    .font(.headline).foregroundStyle(selection.color)
                Text("Unavailable").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private func chart(_ metric: WidgetMetric, value: Double) -> some View {
        let color = metric.color
        let compact = layout == .compact || (layout == .stacked && selection == .overview)
        let points = history.compactMap { item in metric.value(in: item).map { (item.date, $0) } }
        let axes = compact ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 3))
        let labelLayout = compact
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 4))
        return axes {
            labelLayout {
                HStack(spacing: 3) {
                    Image(systemName: metric.icon).widgetAccentable()
                    Text(metric.label)
                }
                .font(compact ? .caption2.bold() : .caption.bold())
                .foregroundStyle(color)
                if !compact { Spacer(minLength: 0) }
                Text(value / 100, format: .percent.precision(.fractionLength(0)))
                    .font(.system(compact ? .headline : (selection == .overview ? .title2 : .title), design: .rounded, weight: .bold))
                    .monospacedDigit()
            }
            .frame(width: compact ? 55 : nil, alignment: .leading)
            .layoutPriority(1)
            if points.count >= 2 {
                trend(points, color: color)
            } else {
                MiniMeter(value: value / 100, color: color, track: color.opacity(0.16))
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func trend(_ samples: [(Date, Double)], color: Color) -> some View {
        GeometryReader { proxy in
            let start = samples.first?.0 ?? sample.date
            let span = max(sample.date.timeIntervalSince(start), 1)
            let points = samples.map { date, value in
                CGPoint(x: proxy.size.width * min(max(date.timeIntervalSince(start) / span, 0), 1),
                        y: max(proxy.size.height - 4, 0) * (1 - value / 100) + 2)
            }
            ZStack {
                StatsAreaShape(points: points)
                    .fill(LinearGradient(colors: [color.opacity(0.45), color.opacity(0.02)],
                                         startPoint: .top, endPoint: .bottom))
                StatsLineShape(points: points)
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}
#endif
