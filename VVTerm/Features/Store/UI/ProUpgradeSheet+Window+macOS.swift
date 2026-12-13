#if os(macOS)
import AppKit
import Combine
import SwiftUI

@MainActor
final class ProUpgradeWindowPresenter: ObservableObject {
    typealias MakeWindow = @MainActor (
        _ source: PaywallSource,
        _ onDismiss: @escaping @MainActor () -> Void,
        _ onWindowClosed: @escaping @MainActor () -> Void
    ) -> any ProUpgradeWindowHandling

    private struct ActiveWindow {
        let id: UUID
        let handle: any ProUpgradeWindowHandling
    }

    private let makeWindow: MakeWindow
    private let noteReusedPresentation: @MainActor () -> Void
    private var activeWindow: ActiveWindow?
    private var onClose: (() -> Void)?

    init(
        storeManager: StoreManager,
        serverManager: ServerManager
    ) {
        makeWindow = { source, onDismiss, onWindowClosed in
            ProUpgradeAppKitWindow(
                storeManager: storeManager,
                serverManager: serverManager,
                source: source,
                onDismiss: onDismiss,
                onWindowClosed: onWindowClosed
            )
        }
        noteReusedPresentation = storeManager.notePaywallPresented
    }

    init(
        makeWindow: @escaping MakeWindow,
        noteReusedPresentation: @escaping @MainActor () -> Void
    ) {
        self.makeWindow = makeWindow
        self.noteReusedPresentation = noteReusedPresentation
    }

    func show(
        source: PaywallSource,
        onClose: @escaping () -> Void
    ) {
        if let activeWindow, activeWindow.handle.isVisible {
            self.onClose = onClose
            activeWindow.handle.refresh(source: source)
            noteReusedPresentation()
            activeWindow.handle.present()
            return
        }

        let windowID = UUID()
        let window = makeWindow(
            source,
            { [weak self] in self?.close() },
            { [weak self] in self?.windowDidClose(id: windowID) }
        )
        activeWindow = ActiveWindow(id: windowID, handle: window)
        self.onClose = onClose
        window.present()
    }

    func close() {
        activeWindow?.handle.close()
    }

    private func windowDidClose(id: UUID) {
        guard activeWindow?.id == id else { return }
        activeWindow = nil
        let closeHandler = onClose
        onClose = nil
        closeHandler?()
    }
}

@MainActor
final class ProUpgradeWindowContentModel: ObservableObject {
    @Published var source: PaywallSource

    init(source: PaywallSource) {
        self.source = source
    }

    func refresh(source: PaywallSource) {
        self.source = source
    }
}

private struct ProUpgradeWindowContent: View {
    @ObservedObject var model: ProUpgradeWindowContentModel
    let onDismiss: () -> Void

    var body: some View {
        ProUpgradeSheet(source: model.source, onDismiss: onDismiss)
    }
}

@MainActor
private final class ProUpgradeAppKitWindow: NSObject, ProUpgradeWindowHandling, NSWindowDelegate {
    private let model: ProUpgradeWindowContentModel
    private let window: NSWindow
    private let onWindowClosed: @MainActor () -> Void

    init(
        storeManager: StoreManager,
        serverManager: ServerManager,
        source: PaywallSource,
        onDismiss: @escaping @MainActor () -> Void,
        onWindowClosed: @escaping @MainActor () -> Void
    ) {
        let model = ProUpgradeWindowContentModel(source: source)
        let rootView = ProUpgradeWindowContent(model: model, onDismiss: onDismiss)
            .environmentObject(storeManager)
            .environmentObject(serverManager)
        let hostingController = NSHostingController(rootView: rootView)

        self.model = model
        self.window = NSWindow(contentViewController: hostingController)
        self.onWindowClosed = onWindowClosed
        super.init()

        ProUpgradeWindowChrome.configure(window, setInitialSize: true, source: source)
        window.delegate = self
        window.center()
    }

    var isVisible: Bool { window.isVisible }

    func refresh(source: PaywallSource) {
        model.refresh(source: source)
        ProUpgradeWindowChrome.configure(window, setInitialSize: false, source: source)
    }

    func present() {
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        onWindowClosed()
    }
}

enum ProUpgradeWindowChrome {
    private static let toolbarIdentifier = NSToolbar.Identifier("ProUpgradeWindowToolbar")
    private static let titlebarAccessoryIdentifier = NSUserInterfaceItemIdentifier("ProUpgradeTitlebarAccessory")

    static func configure(_ window: NSWindow, setInitialSize: Bool, source: PaywallSource = .general) {
        window.title = source.paywallTitle
        window.subtitle = source.paywallSubtitle
        window.styleMask.insert([.titled, .closable, .resizable])
        window.styleMask.remove(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = .windowBackgroundColor
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 500, height: 620)

        if setInitialSize {
            window.setContentSize(NSSize(width: 520, height: 780))
        }

        if window.toolbar?.identifier != toolbarIdentifier {
            let toolbar = NSToolbar(identifier: toolbarIdentifier)
            toolbar.displayMode = .iconOnly
            toolbar.showsBaselineSeparator = false
            toolbar.allowsUserCustomization = false
            window.toolbar = toolbar
        } else {
            window.toolbar?.showsBaselineSeparator = false
        }
        window.toolbarStyle = .unified

        installTitlebarAccessory(in: window, source: source)
    }

    private static func installTitlebarAccessory(in window: NSWindow, source: PaywallSource) {
        if let existing = window.titlebarAccessoryViewControllers.first(where: {
            $0.view.identifier == titlebarAccessoryIdentifier
        }) {
            (existing.view as? ProUpgradeTitlebarView)?.updateText(source: source)
            return
        }

        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .left
        accessory.view = ProUpgradeTitlebarView(identifier: titlebarAccessoryIdentifier, source: source)
        window.addTitlebarAccessoryViewController(accessory)
    }
}

private final class ProUpgradeTitlebarView: NSView {
    private let titleField = NSTextField(labelWithString: "")
    private let subtitleField = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier, source: PaywallSource) {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 42))
        self.identifier = identifier
        setup()
        updateText(source: source)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func updateText(source: PaywallSource) {
        titleField.stringValue = source.paywallTitle
        subtitleField.stringValue = source.paywallSubtitle
    }

    private func setup() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        titleField.font = .systemFont(ofSize: 14, weight: .semibold)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail

        subtitleField.font = .systemFont(ofSize: 12, weight: .regular)
        subtitleField.textColor = .secondaryLabelColor
        subtitleField.lineBreakMode = .byTruncatingTail

        let stack = NSStackView(views: [titleField, subtitleField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(stack)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 260),
            widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            heightAnchor.constraint(equalToConstant: 42),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1)
        ])
    }
}
#endif
