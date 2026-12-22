import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
import ObjectiveC.runtime

extension MacOSRemoteFileTableView {
    final class InlineEditingTextFieldCell: NSTextFieldCell {
        private let horizontalInset: CGFloat = 8
        private let verticalInset: CGFloat = 3

        override func drawingRect(forBounds rect: NSRect) -> NSRect {
            insetBounds(rect)
        }

        override func edit(
            withFrame rect: NSRect,
            in controlView: NSView,
            editor textObj: NSText,
            delegate: Any?,
            event: NSEvent?
        ) {
            super.edit(
                withFrame: insetBounds(rect),
                in: controlView,
                editor: textObj,
                delegate: delegate,
                event: event
            )
        }

        override func select(
            withFrame rect: NSRect,
            in controlView: NSView,
            editor textObj: NSText,
            delegate: Any?,
            start selStart: Int,
            length selLength: Int
        ) {
            super.select(
                withFrame: insetBounds(rect),
                in: controlView,
                editor: textObj,
                delegate: delegate,
                start: selStart,
                length: selLength
            )
        }

        private func insetBounds(_ rect: NSRect) -> NSRect {
            // AppKit can lay out a new cell at zero size. Excess padding produces a null rect.
            rect.insetBy(
                dx: min(horizontalInset, rect.width / 2),
                dy: min(verticalInset, rect.height / 2)
            )
        }
    }

    final class FilePromiseDelegate: NSObject, NSFilePromiseProviderDelegate {
        let id = UUID()
        let entry: RemoteFileEntry
        private let fileTypeIdentifier: String
        private let export: @MainActor (RemoteFileEntry, URL) async throws -> Void

        init(
            entry: RemoteFileEntry,
            fileTypeIdentifier: String,
            export: @escaping @MainActor (RemoteFileEntry, URL) async throws -> Void
        ) {
            self.entry = entry
            self.fileTypeIdentifier = fileTypeIdentifier
            self.export = export
        }

        func makeProvider() -> NSFilePromiseProvider {
            NSFilePromiseProvider(fileType: fileTypeIdentifier, delegate: self)
        }

        func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
            .main
        }

        func promisedFileName(for fileType: String) -> String {
            let fallbackName = entry.type == .directory ? "Folder" : "download"
            let trimmedName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedName.isEmpty ? fallbackName : trimmedName
        }

        func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
            promisedFileName(for: fileType)
        }

        func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
            Task { @MainActor in
                do {
                    try await export(entry, url)
                    completionHandler(nil)
                } catch {
                    completionHandler(error)
                }
            }
        }
    }

}

@MainActor
private final class MacOSMenuActionTarget: NSObject {
    private let actionHandler: () -> Void

    init(actionHandler: @escaping () -> Void) {
        self.actionHandler = actionHandler
    }

    @objc
    func performAction(_ sender: Any?) {
        actionHandler()
    }
}

private var macOSMenuActionTargetAssociationKey: UInt8 = 0

@MainActor
func makeMacOSMenuItem(
    title: String,
    systemImage: String? = nil,
    keyEquivalent: String = "",
    modifierMask: NSEvent.ModifierFlags = [],
    action: @escaping () -> Void
) -> NSMenuItem {
    let item = NSMenuItem(
        title: title,
        action: #selector(MacOSMenuActionTarget.performAction(_:)),
        keyEquivalent: keyEquivalent
    )
    item.keyEquivalentModifierMask = modifierMask
    if let systemImage {
        item.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: title)
    }

    let target = MacOSMenuActionTarget(actionHandler: action)
    item.target = target
    objc_setAssociatedObject(
        item,
        &macOSMenuActionTargetAssociationKey,
        target,
        .OBJC_ASSOCIATION_RETAIN_NONATOMIC
    )
    return item
}

func makeMacOSSeparatorMenuItem() -> NSMenuItem {
    .separator()
}
#endif
