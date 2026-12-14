#if os(iOS)
import SwiftUI

extension WidgetMetric {
    var label: LocalizedStringKey {
        switch self {
        case .cpu: "CPU"
        case .memory: "RAM"
        case .gpu: "GPU"
        case .storage: "Storage"
        case .network: "Network"
        case .status: "Status"
        case .uptime: "Uptime"
        }
    }

    var icon: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .gpu: "display"
        case .storage: "internaldrive"
        case .network: "arrow.up.arrow.down"
        case .status: "waveform.path.ecg"
        case .uptime: "clock"
        }
    }

    var color: Color {
        switch self {
        case .cpu: .pink
        case .memory: .blue
        case .gpu: .purple
        case .storage: .orange
        case .network: .teal
        case .status: .green
        case .uptime: .indigo
        }
    }
}

extension WidgetCheck {
    var label: LocalizedStringKey {
        switch self {
        case .online: "Online"
        case .failed: "Check failed"
        case .unknown: "Unknown"
        }
    }

    var tint: Color {
        switch self {
        case .online: .green
        case .failed: .orange
        case .unknown: .secondary
        }
    }
}

extension WidgetReading {
    var uptimeText: String {
        guard let uptime, uptime.isFinite, uptime > 0 else { return "—" }
        let units: Set<Duration.UnitsFormatStyle.Unit> = uptime < 60 ? [.seconds] : [.days, .hours, .minutes]
        return Duration.seconds(min(uptime, 3_155_760_000)).formatted(
            .units(allowed: units, width: .narrow, maximumUnitCount: 2)
        )
    }
}

extension WidgetReading.Network {
    static func rate(_ bytes: UInt64) -> String {
        var value = Double(bytes)
        let units = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s", "PB/s", "EB/s"]
        var index = 0
        while value >= 1024 && index < units.count - 1 {
            value /= 1024
            index += 1
        }
        let digits = value < 10 && index > 0 ? 1 : 0
        return value.formatted(.number.precision(.fractionLength(0...digits))) + " " + units[index]
    }

    var incoming: String { "↓ " + Self.rate(download) }
    var outgoing: String { "↑ " + Self.rate(upload) }
}

@available(iOS 17, *)
struct WidgetMetrics: View {
    let selection: [WidgetMetric]
    enum Layout { case stacked, compact, columns, detail }
    let history: [WidgetReading]
    let sample: WidgetReading
    let layout: Layout
    let check: WidgetCheck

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

    @ViewBuilder
    private func chart(_ metric: WidgetMetric) -> some View {
        switch metric {
        case .network, .status, .uptime:
            information(metric)
        case .cpu, .memory, .storage, .gpu:
            percentage(metric)
        }
    }

    private func information(_ metric: WidgetMetric) -> some View {
        let compact = layout == .compact || (layout == .stacked && selection.count > 1)
        let narrow = selection.count > 2 && (layout == .columns || layout == .compact)
        let horizontal = compact && !narrow
        let color = metric == .status ? check.tint : metric.color
        let stack = horizontal ? AnyLayout(HStackLayout(spacing: 4)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
        return stack {
            HStack(spacing: 3) {
                Image(systemName: metric.icon).widgetAccentable()
                Text(metric.label)
            }
            .font(compact || narrow ? .caption2.bold() : .caption.bold())
            .foregroundStyle(color)
            if horizontal { Spacer(minLength: 0) }
            if metric == .network, let network = sample.network {
                VStack(alignment: horizontal ? .trailing : .leading, spacing: compact ? 0 : 3) {
                    Text(network.incoming)
                    Text(network.outgoing).foregroundStyle(.secondary)
                }
                .font(.system(compact ? .caption : (narrow ? .subheadline : .headline), design: .rounded, weight: .semibold))
                .monospacedDigit()
                if !compact { networkTrend }
            } else if metric == .network {
                Text("Unavailable").font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 4) {
                    if metric == .status {
                        Circle().fill(color).frame(width: 7, height: 7)
                        if check == .failed && (compact || narrow) {
                            Text("Failed").accessibilityLabel("Check failed")
                        } else {
                            Text(check.label)
                        }
                    } else {
                        Text(sample.uptimeText).monospacedDigit()
                    }
                }
                .font(.system(compact ? .subheadline : (narrow ? .headline : .title2), design: .rounded, weight: .bold))
                if metric == .uptime, !compact, !narrow, let seconds = sample.uptime {
                    let boot = sample.date.addingTimeInterval(-min(seconds, 3_155_760_000))
                    Text(boot, format: .dateTime.month().day().hour().minute())
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: narrow ? .topLeading : .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var networkTrend: some View {
        let samples = history.compactMap { item in item.network.map { (item.date, $0) } }
        if samples.count > 1 {
            let peak = samples.reduce(1.0) { max($0, Double($1.1.download), Double($1.1.upload)) }
            ZStack {
                trend(samples.map { ($0.0, Double($0.1.download)) }, color: .teal, maximum: peak)
                trend(samples.map { ($0.0, Double($0.1.upload)) }, color: .blue, maximum: peak)
            }
        }
    }

    private func percentage(_ metric: WidgetMetric) -> some View {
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

    private func trend(_ samples: [(Date, Double)], color: Color, maximum: Double = 100) -> some View {
        GeometryReader { proxy in
            let start = samples.first?.0 ?? sample.date
            let span = max(sample.date.timeIntervalSince(start), 1)
            let points = samples.map { date, value in
                CGPoint(x: proxy.size.width * min(max(date.timeIntervalSince(start) / span, 0), 1),
                        y: max(proxy.size.height - 4, 0) * (1 - value / maximum) + 2)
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
