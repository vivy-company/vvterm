#if os(iOS)
import SwiftUI

extension WidgetMetric {
    var label: LocalizedStringKey {
        switch self {
        case .cpu: "CPU"
        case .memory: "RAM"
        case .gpu: "GPU"
        case .storage: "Storage"
        }
    }

    var icon: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .gpu: "display"
        case .storage: "internaldrive"
        }
    }

    var color: Color {
        switch self {
        case .cpu: .pink
        case .memory: .blue
        case .gpu: .purple
        case .storage: .orange
        }
    }
}

@available(iOS 17, *)
struct WidgetMetrics: View {
    let selection: [WidgetMetric]
    enum Layout { case stacked, compact, columns, detail }
    let history: [WidgetReading]
    let sample: WidgetReading
    let layout: Layout

    var body: some View {
        if layout == .detail && selection.count == 4 {
            VStack(spacing: 12) {
                HStack(spacing: 16) { ForEach(selection.prefix(2)) { chart($0) } }
                HStack(spacing: 16) { ForEach(selection.suffix(2)) { chart($0) } }
            }
        } else {
            let stack = layout == .stacked || layout == .detail
                ? AnyLayout(VStackLayout(spacing: 5))
                : AnyLayout(HStackLayout(spacing: selection.count > 2 ? 10 : 16))
            stack { ForEach(selection) { chart($0) } }
        }
    }

    private func chart(_ metric: WidgetMetric) -> some View {
        let color = metric.color
        let narrow = selection.count > 2 && (layout == .columns || layout == .compact)
        let sideways = (layout == .compact && !narrow) || (layout == .stacked && selection.count > 1)
        let axes = sideways ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 3))
        let labelLayout = sideways || narrow
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 4))
        let size: Font.TextStyle = sideways || layout == .compact ? .headline : (selection.count == 1 ? .title : .title2)
        return axes {
            labelLayout {
                HStack(spacing: 3) {
                    Image(systemName: metric.icon).widgetAccentable()
                    Text(metric.label)
                }
                .font(sideways || narrow ? .caption2.bold() : .caption.bold())
                .foregroundStyle(color)
                if !sideways && !narrow { Spacer(minLength: 0) }
                if let value = metric.value(in: sample) {
                    Text(value / 100, format: .percent.precision(.fractionLength(0)))
                        .font(.system(size, design: .rounded, weight: .bold))
                        .monospacedDigit()
                } else {
                    Text("—").font(.headline).foregroundStyle(.secondary)
                        .accessibilityLabel("Unavailable")
                }
            }
            .frame(width: sideways ? 55 : nil, alignment: .leading)
            .frame(maxWidth: narrow ? .infinity : nil, alignment: .leading)
            .layoutPriority(1)
            if let value = metric.value(in: sample) {
                let points = history.compactMap { item in metric.value(in: item).map { (item.date, $0) } }
                if points.count >= 2 {
                    trend(points, color: color)
                } else {
                    MiniMeter(value: value / 100, color: color, track: color.opacity(0.16))
                        .frame(maxHeight: .infinity)
                }
            } else if selection.count == 1 {
                Text("Unavailable").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 0)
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
