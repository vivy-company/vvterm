#if os(iOS)
import SwiftUI

struct SharedTerminalTabsBar: View {
    let tabs: [TerminalTab]
    @Binding var selectedTabId: UUID?
    @ObservedObject var projection: TerminalServerToolbarTabStripProjection
    let onClose: (TerminalTab) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionNamespace

    private let minTabWidth: CGFloat = 120

    var body: some View {
        GeometryReader { proxy in
            let count = max(tabs.count, 1)
            let availableWidth = max(proxy.size.width - ServerViewTopTabBarMetrics.horizontalPadding * 2, 0)
            let totalSpacing = ServerViewTopTabBarMetrics.tabSpacing * CGFloat(max(count - 1, 0))
            let itemWidth = count > 0 ? (availableWidth - totalSpacing) / CGFloat(count) : 0
            let useEqualWidth = itemWidth >= minTabWidth

            Group {
                if useEqualWidth {
                    HStack(spacing: ServerViewTopTabBarMetrics.tabSpacing) {
                        ForEach(tabs) { tab in
                            let item = tabItem(for: tab)
                            SharedTerminalTabButton(
                                tabId: tab.id,
                                title: item?.title ?? tab.title,
                                statusColor: statusColor(for: item),
                                isSelected: selectedTabId == tab.id,
                                fixedWidth: itemWidth,
                                selectionNamespace: selectionNamespace,
                                onSelect: { selectedTabId = tab.id },
                                onClose: { onClose(tab) }
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ServerViewTopTabBarMetrics.horizontalPadding)
                    .padding(.vertical, ServerViewTopTabBarMetrics.barVerticalInset)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: ServerViewTopTabBarMetrics.tabSpacing) {
                            ForEach(tabs) { tab in
                                let item = tabItem(for: tab)
                                SharedTerminalTabButton(
                                    tabId: tab.id,
                                    title: item?.title ?? tab.title,
                                    statusColor: statusColor(for: item),
                                    isSelected: selectedTabId == tab.id,
                                    fixedWidth: nil,
                                    selectionNamespace: selectionNamespace,
                                    onSelect: { selectedTabId = tab.id },
                                    onClose: { onClose(tab) }
                                )
                                .frame(minWidth: minTabWidth)
                            }
                        }
                        .padding(.horizontal, ServerViewTopTabBarMetrics.horizontalPadding)
                        .padding(.vertical, ServerViewTopTabBarMetrics.barVerticalInset)
                        .animation(nil, value: tabs.map(\.id))
                    }
                }
            }
            .animation(
                reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82),
                value: selectedTabId
            )
        }
        .frame(height: ServerViewTopTabBarMetrics.barHeight)
        .background(
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.08))
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
        )
        .clipShape(Capsule(style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("vvterm.terminal.tabs")
    }

    private func tabItem(for tab: TerminalTab) -> TerminalServerToolbarTabItem? {
        projection.state.items.first { $0.id == tab.id }
    }

    private func statusColor(for item: TerminalServerToolbarTabItem?) -> Color {
        switch item?.connectionState ?? .idle {
        case .connected:
            return .green
        case .connecting, .reconnecting:
            return .orange
        case .failed:
            return .red
        case .disconnected, .idle:
            return .secondary
        }
    }
}

private struct SharedTerminalTabButton: View {
    let tabId: UUID
    let title: String
    let statusColor: Color
    let isSelected: Bool
    let fixedWidth: CGFloat?
    let selectionNamespace: Namespace.ID
    let onSelect: () -> Void
    let onClose: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)

                Text(title)
                    .font(.callout)
                    .lineLimit(1)
            }
            .padding(.leading, 14)
            .padding(.trailing, 36)
            .padding(.vertical, ServerViewTopTabBarMetrics.tabVerticalPadding)
            .frame(height: ServerViewTopTabBarMetrics.tabHeight)
            .frame(width: fixedWidth, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityIdentifier("vvterm.terminal.tab.\(tabId)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .background {
            if isSelected {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.18))
                    .matchedGeometryEffect(id: "selection", in: selectionNamespace)
            }
        }
        .overlay(alignment: .trailing) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.primary.opacity(0.92))
                    .frame(width: 20, height: 20)
                    .background(
                        Circle()
                            .fill(Color.primary.opacity(isSelected ? 0.16 : 0.12))
                            .overlay(
                                Circle()
                                    .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                            )
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Close Tab"))
            .accessibilityIdentifier("vvterm.terminal.closeTab.\(tabId)")
            .padding(.trailing, 8)
        }
    }
}
#endif
