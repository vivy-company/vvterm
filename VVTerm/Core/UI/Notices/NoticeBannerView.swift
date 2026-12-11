import SwiftUI

struct NoticeBannerView: View {
    enum Layout {
        case inline
        case stacked
    }

    let item: NoticeItem
    var surfaceStyle: NoticeSurfaceStyle = .standard
    var layout: Layout = .inline
    @State private var isShowingDetail = false

    var body: some View {
        Group {
            switch layout {
            case .stacked:
                HStack(alignment: .top, spacing: 10) {
                    leadingView
                    VStack(alignment: .leading, spacing: 8) {
                        noticeText
                        controls
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            case .inline:
                NoticeGlassGroup(spacing: 10) {
                    HStack(spacing: 10) {
                        leadingView
                        noticeText
                        controls
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .noticeSurface(
                        style: surfaceStyle,
                        prominence: .emphasized,
                        cornerRadius: NoticeMetrics.notificationCornerRadius,
                        shadowRadius: 14,
                        shadowY: 8
                    )
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("vvterm.notice.banner")
        .frame(maxWidth: NoticeMetrics.bannerMaxWidth)
        .sheet(isPresented: $isShowingDetail) {
            if let detail = item.detail {
                NoticeDetailView(detail: detail)
            }
        }
    }

    private var noticeText: some View {
        VStack(alignment: .leading, spacing: item.title == nil ? 0 : 2) {
            if let title = item.title {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(surfaceStyle.primaryForegroundColor)
                    .lineLimit(layout == .stacked ? nil : 1)
            }

            Text(item.message)
                .font(.subheadline)
                .foregroundStyle(surfaceStyle.secondaryForegroundColor)
                .lineLimit(layout == .stacked ? nil : (item.title == nil ? 2 : 1))
        }
        .fixedSize(horizontal: false, vertical: layout == .stacked)
    }

    @ViewBuilder
    private var controls: some View {
        if item.detail != nil {
            Button(String(localized: "Details")) {
                isShowingDetail = true
            }
            .noticeSecondaryButtonStyle()
            .font(.caption.weight(.semibold))
            .accessibilityIdentifier("vvterm.notice.details")
        }

        if let action = item.action {
            Button(action.title, role: action.role, action: action.handler)
                .noticeSecondaryButtonStyle()
                .font(.caption.weight(.semibold))
                .accessibilityIdentifier("vvterm.notice.action.\(action.id)")
        }

        if let dismissAction = item.dismissAction {
            Button(action: dismissAction) {
                Image(systemName: "xmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(surfaceStyle.secondaryForegroundColor)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Dismiss"))
            .accessibilityIdentifier("vvterm.notice.dismiss")
        }
    }

    @ViewBuilder
    private var leadingView: some View {
        switch resolvedLeading {
        case .none:
            EmptyView()
        case .activity:
            ProgressView()
                .progressViewStyle(.circular)
                .tint(item.level.tintColor)
                .controlSize(.small)
        case .icon(let systemName):
            Image(systemName: systemName)
                .font((layout == .stacked ? Font.title2 : .subheadline).weight(.semibold))
                .foregroundStyle(item.level.tintColor)
        }
    }

    private var resolvedLeading: NoticeLeading {
        switch item.leading {
        case .none:
            return .icon(item.level.defaultIconSystemName)
        default:
            return item.leading
        }
    }

}

private struct NoticeDetailView: View {
    let detail: String

    @Environment(\.dismiss) private var dismiss
    @State private var didCopy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(detail)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .accessibilityIdentifier("vvterm.notice.detailText")
            }
            .navigationTitle(String(localized: "Diagnostics"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    SheetDismissButton { dismiss() }
                    .accessibilityIdentifier("vvterm.notice.detailClose")
                }

                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Clipboard.copy(detail)
                        didCopy = true
                    } label: {
                        Label(
                            didCopy ? String(localized: "Copied") : String(localized: "Copy Diagnostics"),
                            systemImage: didCopy ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .accessibilityIdentifier("vvterm.notice.copyDiagnostics")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 420)
        #endif
    }
}
