#if os(iOS)
import SwiftUI
import WidgetKit

@available(iOS 17, *)
struct ServerWidgetView: View {
    let entry: ServerWidgetEntry
    @Environment(\.widgetFamily) private var family

    private var tint: Color { entry.metrics.first?.color ?? .mint }
    private var symbol: String { entry.isMonitor ? "chart.bar.fill" : "terminal.fill" }

    private var isPortrait: Bool {
        #if compiler(>=6.4)
        if #available(iOS 27, *) { return family == .systemExtraLargePortrait }
        #endif
        return false
    }

    private var expanded: Bool {
        (family == .systemLarge || family == .systemExtraLarge || isPortrait) && entry.servers.count == 1
    }

    var body: some View {
        Group {
            if entry.needsPro || entry.servers.isEmpty {
                WidgetSetupView(family: family, entry: entry)
            } else if let first = entry.servers.first {
                switch family {
                case .accessoryInline: inline(first)
                case .accessoryCircular: circular(first)
                case .accessoryRectangular:
                    VStack(alignment: .leading, spacing: 1) {
                        title(first)
                        if !entry.isMonitor {
                            HStack(spacing: 10) { links(first) }
                        } else if let reading = entry.reading(first) {
                            HStack(spacing: 6) {
                                ForEach(entry.metrics) { metric in
                                    metricText(metric, reading, first)
                                }
                            }
                            age(displayDate(first, reading))
                        } else {
                            status(first)
                        }
                    }
                    .font(.caption)
                case .systemSmall:
                    small(first)
                default:
                    grid
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .buttonStyle(.plain)
        .privacySensitive()
        .widgetURL(entry.needsPro ? ServerWidgetData.plansURL : entry.servers.first.flatMap { url($0) })
        .containerBackground(for: .widget) {
            LinearGradient(colors: [tint.opacity(0.13), tint.opacity(0.02)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private func url(_ server: WidgetServer) -> URL? {
        let destination: ServerWidgetRoute.Destination = entry.isMonitor && server.supportsSSH ? .stats : .terminal
        return ServerWidgetRoute(id: server.id, destination: destination).url
    }

    private func metricText(_ metric: WidgetMetric, _ reading: WidgetReading, _ server: WidgetServer) -> Text {
        switch metric {
        case .network:
            guard let network = reading.network else { return Text("Unavailable") }
            return Text(verbatim: network.incoming + " " + network.outgoing)
        case .uptime: return Text("↑ \(reading.uptimeText)")
        case .status: return Text(entry.check(server).label)
        default: break
        }
        let value = metric.value(in: reading).map(percent) ?? "—"
        return Text("\(Text(metric.label)) \(value)")
    }

    // A failed check updates Status, but the other metrics still belong to the last good reading.
    private func displayDate(_ server: WidgetServer, _ reading: WidgetReading) -> Date {
        entry.metrics == [.status] ? entry.lastCheck(server) : reading.date
    }

    @ViewBuilder
    private func inline(_ server: WidgetServer) -> some View {
        if let metric = entry.metrics.first, let reading = entry.reading(server) {
            Text("\(server.label) · \(metricText(metric, reading, server)) · \(displayDate(server, reading), style: .time)")
        } else if entry.isMonitor {
            status(server)
        } else {
            Label(server.label, systemImage: symbol)
        }
    }

    @ViewBuilder
    private func circular(_ server: WidgetServer) -> some View {
        if let metric = entry.metrics.first, let reading = entry.reading(server) {
            if metric == .network || metric == .uptime || metric == .status {
                VStack(spacing: 1) {
                    Image(systemName: metric.icon)
                    if metric == .network, let network = reading.network {
                        Text(network.incoming)
                        Text(network.outgoing)
                    } else {
                        metricText(metric, reading, server).lineLimit(2)
                    }
                }
                .font(.caption2.bold())
                .accessibilityElement(children: .combine)
            } else if let value = metric.value(in: reading) {
                Gauge(value: value, in: 0...100) {
                    Image(systemName: metric.icon)
                } currentValueLabel: {
                    Text(percent(value)).monospacedDigit()
                }
                .gaugeStyle(.accessoryCircular)
                .accessibilityLabel(Text("\(server.label) \(Text(metric.label))"))
            } else {
                Image(systemName: metric.icon).accessibilityLabel("Unavailable")
            }
        } else {
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 1) {
                    if entry.check(server) == .failed {
                        Image(systemName: "exclamationmark.triangle")
                        Text("Check failed").font(.caption2).lineLimit(2)
                    } else if entry.isMonitor {
                        Image(systemName: entry.access.allowsStats(at: entry.date) ? "chart.bar" : "lock.fill")
                        Text(server.label).font(.caption2.bold())
                    } else {
                        Image(systemName: symbol)
                        Text(server.label).font(.caption2.bold())
                    }
                }.padding(4)
            }
        }
    }

    @ViewBuilder
    private func small(_ server: WidgetServer) -> some View {
        if entry.isMonitor {
            stats(server)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                title(server)
                if let context = server.context { Text(context).font(.caption2).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                shortcut(server, .terminal, "Terminal", "terminal.fill", .mint)
                if server.supportsSSH {
                    HStack(spacing: 6) {
                        shortcut(server, .files, "Files", "folder.fill", .blue)
                        shortcut(server, .stats, "Stats", "chart.bar.fill", .pink)
                    }
                }
            }
        }
    }

    private var grid: some View {
        let columns = family == .systemExtraLarge && entry.servers.count > 1 ? 2 : 1
        let rows = entry.servers.indices.filter { $0 % columns == 0 }
        return VStack(spacing: 8) {
            ForEach(rows, id: \.self) { row in
                if row > 0 { Divider() }
                HStack(spacing: 16) {
                    ForEach(entry.servers.dropFirst(row).prefix(columns)) { server in
                        if let url = url(server) {
                            if entry.isMonitor {
                                Link(destination: url) { stats(server) }
                            } else {
                                shortcuts(server)
                            }
                        }
                    }
                    if columns == 2 && row + 1 == entry.servers.count { Color.clear }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private func title(_ server: WidgetServer) -> some View {
        Label {
            Text(server.label).font(.headline.weight(.bold))
        } icon: {
            Image(systemName: "server.rack").foregroundStyle(tint).widgetAccentable()
        }
    }

    private var dense: Bool {
        entry.servers.count >= 3
    }

    private func shortcuts(_ server: WidgetServer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                title(server).layoutPriority(1)
                Spacer(minLength: 0)
                if let context = server.context { Text(context).font(.caption).foregroundStyle(.secondary) }
            }
            if expanded {
                VStack(spacing: 10) { links(server) }
            } else {
                HStack(spacing: 8) { links(server) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private func links(_ server: WidgetServer) -> some View {
        shortcut(server, .terminal, "Terminal", "terminal.fill", .mint)
        if server.supportsSSH {
            shortcut(server, .files, "Files", "folder.fill", .blue)
            shortcut(server, .stats, "Stats", "chart.bar.fill", .pink)
        }
    }

    @ViewBuilder
    private func shortcut(_ server: WidgetServer, _ destination: ServerWidgetRoute.Destination,
                          _ label: LocalizedStringKey, _ icon: String, _ color: Color) -> some View {
        if let url = ServerWidgetRoute(id: server.id, destination: destination).url {
            Link(destination: url) {
                if family == .accessoryRectangular {
                    Image(systemName: icon).frame(maxWidth: .infinity)
                } else if family == .systemSmall {
                    HStack(spacing: 5) {
                        Image(systemName: icon).foregroundStyle(color)
                        if destination == .terminal { Text(label).font(.subheadline.bold()) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 11))
                } else {
                    let layout = expanded || dense ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 7))
                    layout {
                        Image(systemName: icon)
                            .font(dense ? .body : .title2)
                            .foregroundStyle(color)
                            .widgetAccentable()
                        Text(label).font(expanded ? .headline : .subheadline.weight(.semibold))
                        if expanded {
                            Spacer()
                            Image(systemName: "arrow.up.right").foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, expanded ? 16 : 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: dense ? 13 : 18))
                }
            }
            .accessibilityLabel(Text(label))
        }
    }

    private func stats(_ server: WidgetServer) -> some View {
        VStack(alignment: .leading, spacing: dense ? 4 : 7) {
            HStack(spacing: 4) {
                title(server).layoutPriority(1)
                Spacer(minLength: 0)
                if family != .systemSmall, let sample = entry.reading(server) { age(displayDate(server, sample)) }
            }
            if let reading = entry.reading(server) {
                let history = entry.readings[server.id] ?? []
                if family == .systemSmall {
                    WidgetMetrics(selection: entry.metrics, history: history, sample: reading, layout: .stacked, check: entry.check(server))
                    age(displayDate(server, reading))
                } else if expanded {
                    if let context = server.context { Text(context).font(.caption).foregroundStyle(.secondary) }
                    WidgetMetrics(selection: entry.metrics, history: history, sample: reading, layout: .detail, check: entry.check(server))
                    if entry.metrics.contains(.memory) { details(reading) }
                } else {
                    WidgetMetrics(selection: entry.metrics, history: history, sample: reading, layout: dense ? .compact : .columns, check: entry.check(server))
                    if !dense && entry.metrics.count == 2 && entry.metrics.contains(.memory) { details(reading) }
                }
            } else {
                status(server).frame(maxHeight: .infinity, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func details(_ reading: WidgetReading) -> some View {
        HStack(spacing: 6) {
            if !entry.metrics.contains(.uptime), reading.uptime != nil {
                Image(systemName: "clock").accessibilityLabel("Uptime")
                Text(reading.uptimeText)
            }
            Spacer(minLength: 0)
            if let total = reading.memoryCapacity {
                Image(systemName: "memorychip")
                Text("\(capacity(Double(total) * reading.memory / 100)) / \(capacity(Double(total)))")
            }
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(.secondary)
    }

    private func capacity(_ bytes: Double) -> String {
        Measurement(value: bytes / 1_073_741_824, unit: UnitInformationStorage.gibibytes)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided,
                                    numberFormatStyle: .number.precision(.fractionLength(0...1))))
    }

    @ViewBuilder
    private func status(_ server: WidgetServer) -> some View {
        Group {
            if server.name == nil { Label("Locked", systemImage: "lock.fill") }
            else if !server.supportsSSH { Text("Stats unavailable") }
            else if !entry.access.allowsStats(at: entry.date) { Text("Verify Pro in VVTerm") }
            else if entry.check(server) == .failed { Label("Check failed", systemImage: "exclamationmark.triangle") }
            else if entry.metrics.contains(.status), entry.failedChecks[server.id] != nil { Text("Unknown") }
            else { Text("Open Stats to update") }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
    }

    private func age(_ date: Date) -> some View {
        Label {
            if Calendar.current.isDate(date, inSameDayAs: entry.date) {
                Text(date, style: .time).monospacedDigit()
            } else {
                Text(date, style: .date)
            }
        } icon: {
            Image(systemName: "clock.arrow.circlepath")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    private func percent(_ value: Double) -> String {
        (value / 100).formatted(.percent.precision(.fractionLength(0)))
    }
}
#endif
