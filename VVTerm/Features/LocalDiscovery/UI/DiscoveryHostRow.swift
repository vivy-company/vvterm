import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct DiscoveryHostRow: View {
    let host: DiscoveredSSHHost

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack")
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(host.displayName)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(host.displayEndpoint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                ForEach(Array(host.sources).sorted(by: { $0.rawValue < $1.rawValue }), id: \.self) { source in
                    Text(source.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }

                if let latencyMs = host.latencyMs {
                    Text(String(format: String(localized: "%lldms"), Int64(latencyMs)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(Rectangle())
    }
}

#if os(macOS)
struct DiscoveryHostSwitcherRow: View {
    let host: DiscoveredSSHHost
    let isSelected: Bool
    let isHovered: Bool
    let onSelect: () -> Void
    let onUse: () -> Void

    @Environment(\.controlActiveState) private var controlActiveState

    private var selectionFillColor: Color {
        let base = NSColor.unemphasizedSelectedContentBackgroundColor
        let alpha: Double = controlActiveState == .key ? 0.26 : 0.18
        return Color(nsColor: base).opacity(alpha)
    }

    private var selectedTextColor: Color {
        Color(nsColor: .selectedTextColor)
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack")
                .font(.body)
                .foregroundStyle(isSelected ? selectedTextColor.opacity(0.9) : .secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(host.displayName)
                    .font(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(isSelected ? selectedTextColor : .primary)
                    .lineLimit(1)

                Text(host.displayEndpoint)
                    .font(.caption)
                    .foregroundStyle(isSelected ? selectedTextColor.opacity(0.85) : .secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                ForEach(Array(host.sources).sorted(by: { $0.rawValue < $1.rawValue }), id: \.self) { source in
                    Text(source.label)
                        .font(.caption2)
                        .foregroundStyle(isSelected ? selectedTextColor.opacity(0.85) : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            (isSelected ? selectedTextColor.opacity(0.15) : Color.primary.opacity(0.06)),
                            in: Capsule()
                        )
                }

                if let latencyMs = host.latencyMs {
                    Text(String(format: String(localized: "%lldms"), Int64(latencyMs)))
                        .font(.caption2)
                        .foregroundStyle(isSelected ? selectedTextColor.opacity(0.85) : .secondary)
                }

                if isHovered || isSelected {
                    Button {
                        onUse()
                    } label: {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(isSelected ? selectedTextColor.opacity(0.9) : .secondary)
                            .imageScale(.medium)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isSelected ? selectionFillColor : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture {
            onSelect()
        }
        .contextMenu {
            Button(String(localized: "Use")) {
                onUse()
            }
        }
    }
}
#endif
