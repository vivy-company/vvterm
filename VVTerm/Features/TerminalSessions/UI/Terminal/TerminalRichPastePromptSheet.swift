import Foundation
import Combine
import OSLog
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct TerminalRichPastePromptSheet: View {
    let prompt: TerminalRichPasteUIModel.Prompt
    let onUploadOnce: () -> Void
    let onAlwaysUpload: () -> Void
    let onPasteText: (() -> Void)?
    let onCancel: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        #if os(iOS)
        NavigationStack {
            contentBody
                .navigationTitle(prompt.title)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    actionRow
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        closeButton
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .interactiveDismissDisabled()
        }
        .adaptiveSoftScrollEdges()
        #else
        VStack(spacing: 0) {
            DialogSheetHeader(title: LocalizedStringKey(prompt.title)) {
                cancelAndDismiss()
            }

            Divider()

            contentBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            actionRow
        }
        .frame(minWidth: 520, minHeight: 500)
        #endif
    }

    private var closeButton: some View {
        #if os(iOS)
        SheetDismissButton(fallbackLabel: .icon, action: cancelAndDismiss)
        #else
        Button {
            cancelAndDismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(Color.primary.opacity(0.08))
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
        #endif
    }

    private var contentBody: some View {
        VStack(spacing: 18) {
            previewCard
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            promptCopy
        }
        .frame(maxWidth: 520)
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var actionRow: some View {
        #if os(macOS)
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                actionButton(
                    title: String(localized: "Upload image"),
                    systemImage: "arrow.up.circle",
                    isPrimary: false,
                    action: confirmAndDismiss(onUploadOnce)
                )

                actionButton(
                    title: String(localized: "Always Upload"),
                    systemImage: "bolt.badge.checkmark",
                    isPrimary: true,
                    action: confirmAndDismiss(onAlwaysUpload)
                )
            }

            if let onPasteText {
                actionButton(
                    title: String(localized: "Paste Text Instead"),
                    systemImage: "text.insert",
                    isPrimary: false,
                    action: confirmAndDismiss(onPasteText)
                )
                .frame(maxWidth: 460)
            }
        }
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 20)
        #else
        VStack(spacing: 10) {
            actionButton(
                title: String(localized: "Always Upload"),
                systemImage: "bolt.badge.checkmark",
                isPrimary: true,
                action: confirmAndDismiss(onAlwaysUpload)
            )

            actionButton(
                title: String(localized: "Upload image"),
                systemImage: "arrow.up.circle",
                isPrimary: false,
                action: confirmAndDismiss(onUploadOnce)
            )

            if let onPasteText {
                actionButton(
                    title: String(localized: "Paste Text Instead"),
                    systemImage: "text.insert",
                    isPrimary: false,
                    action: confirmAndDismiss(onPasteText)
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        #endif
    }

    private func actionButton(
        title: String,
        systemImage: String,
        isPrimary: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 52)
                .font(isPrimary ? .headline : .callout.weight(.semibold))
                .foregroundStyle(isPrimary ? Color.white : Color.secondary)
                .background {
                    if isPrimary {
                        Capsule(style: .continuous)
                            .fill(Color.accentColor)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private var promptCopy: some View {
        VStack(spacing: 8) {
            Text(prompt.message)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineSpacing(2)

            Text(String(localized: "Always Upload skips this prompt next time."))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var previewCard: some View {
        if let previewImage {
            previewImage
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity)
                .frame(maxHeight: .infinity, alignment: .top)
                .frame(minHeight: 300)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                }
                .shadow(color: Color.black.opacity(0.18), radius: 20, x: 0, y: 10)
        } else {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .frame(maxWidth: .infinity)
                .frame(maxHeight: .infinity)
                .frame(minHeight: 300)
                .overlay {
                    VStack(spacing: 12) {
                        Image(systemName: "photo.badge.arrow.down")
                            .font(.system(size: 34, weight: .semibold))
                            .foregroundStyle(Color.accentColor)

                        Text(String(localized: "Image ready to upload"))
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                }
        }
    }

    private var previewImage: Image? {
        guard let data = prompt.previewImageData else { return nil }
        #if os(iOS)
        guard let image = UIImage(data: data) else { return nil }
        return Image(uiImage: image)
        #else
        guard let image = NSImage(data: data) else { return nil }
        return Image(nsImage: image)
        #endif
    }

    private func confirmAndDismiss(_ action: @escaping () -> Void) -> () -> Void {
        {
            action()
            dismiss()
        }
    }

    private func cancelAndDismiss() {
        onCancel()
        dismiss()
    }
}
