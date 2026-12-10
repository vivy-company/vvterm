#if os(iOS) && compiler(>=6.4)
import SwiftUI

/// Keep the header, tabs, and action in one view so the whole group moves together.
@available(iOS 27, *)
struct ReorderableServerGroup<Heading: View, Row: View, Action: View>: View {
    let entries: [SessionListEntry]
    @Binding var expanded: Bool
    @ViewBuilder let heading: () -> Heading
    @ViewBuilder let row: (SessionListEntry) -> Row
    @ViewBuilder let action: () -> Action

    @State private var tabListHeight: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                heading()
                Button {
                    withAnimation { expanded.toggle() }
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                        .font(.footnote.weight(.bold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }
            .padding(.leading, 20)
            .padding(.trailing, 4)
            .font(.subheadline.weight(.semibold))

            if expanded {
                if !entries.isEmpty {
                    List {
                        Section {
                            ForEach(entries) { entry in
                                row(entry).listRowInsets(EdgeInsets())
                            }
                        }
                        .listSectionMargins(.all, 0)
                        .listSectionSeparator(.hidden)
                    }
                    .listStyle(.insetGrouped)
                    .environment(\.defaultMinListRowHeight, 0)
                    .scrollContentBackground(.hidden)
                    .contentMargins(0, for: .scrollContent)
                    .scrollDisabled(true)
                    .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, height in
                        if height > 0 { tabListHeight = height }
                    }
                    .frame(height: tabListHeight ?? CGFloat(entries.count) * SessionListRow.groupedMinimumHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                }
                action()
            }
        }
    }
}
#endif
