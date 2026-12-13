#if os(iOS)
import SwiftUI
import WidgetKit

@available(iOS 17, *)
struct WidgetSetupView: View {
    let family: WidgetFamily
    let entry: ServerWidgetEntry
    private var locked: Bool { entry.needsPro }

    private var color: Color { locked ? .purple : (entry.metric != nil ? .blue : .mint) }
    private var icon: String { locked ? "lock.fill" : "server.rack" }
    private var title: LocalizedStringKey {
        if !locked { return entry.needsFirstServer ? "Add Server" : "Choose servers" }
        return entry.access == .expired ? "Pro access expired" : "VVTerm Pro"
    }

    private var instruction: LocalizedStringKey {
        if locked { return "System Monitor requires Pro." }
        if entry.needsFirstServer { return "Open VVTerm and save a server first." }
        return "Hold this widget, tap Edit Widget, then choose a server."
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: locked ? icon : "plus").accessibilityLabel(Text(title))
            }
        case .accessoryInline:
            Label(locked || entry.needsFirstServer ? title : "Edit Widget", systemImage: icon)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(title, systemImage: icon).font(.headline)
                Text(locked ? "Tap to view plans or restore." :
                     (entry.needsFirstServer ? instruction : "Edit the Lock Screen, then tap this widget."))
                    .font(.caption2).lineLimit(2)
            }
        case .systemSmall, .systemMedium:
            compact
        default:
            large
        }
    }

    private var compact: some View {
        let small = family == .systemSmall
        return VStack(alignment: .leading, spacing: small ? 6 : 10) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.headline)
                    .foregroundStyle(color)
                    .widgetAccentable()
                Text(title).font(.headline.bold())
            }
            if locked { Spacer(minLength: 0) }
            Text(instruction)
                .font(small ? .caption : .subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            if locked {
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.right")
                    let label: LocalizedStringKey = small ? "View Plans" : "View plans or restore"
                    Text(label)
                }
                .font(.caption.bold())
                .foregroundStyle(color)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: small ? 30 : 34)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: locked ? "lock.rectangle.stack.fill" : "server.rack")
                .font(.largeTitle)
                .foregroundStyle(color)
                .widgetAccentable()
            Text(title).font(.title2.bold())
            if locked {
                Text("See CPU, memory and the last check time with VVTerm Pro.")
                    .font(.body).foregroundStyle(.secondary).lineLimit(3)
                Spacer(minLength: 0)
                step("arrow.up.right", "View plans or restore")
            } else {
                if entry.needsFirstServer {
                    Text(instruction).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                step("1.circle.fill", "Touch and hold this widget.")
                step("2.circle.fill", "Tap Edit Widget.")
                step("3.circle.fill", "Choose servers")
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func step(_ icon: String, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 24)
            Text(text).font(.subheadline.weight(.semibold)).lineLimit(2)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 62, alignment: .leading)
        .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 14))
    }
}
#endif
