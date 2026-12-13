#if os(macOS)
import AppKit
import Combine
import SwiftUI

extension ProUpgradeSheet {
    func platformBody<Content: View>(
        sheetContent: Content,
        source: PaywallSource,
        onClose: @escaping () -> Void
    ) -> some View {
        sheetContent
    }

    func platformSheetLayout<Content: View, Footer: View>(
        content: Content,
        footer: Footer,
        source: PaywallSource
    ) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                content
                    .padding(.horizontal, 22)
                    .padding(.top, 18)
                    .padding(.bottom, 18)
            }
            .scrollIndicators(.automatic)

            footer
        }
        .frame(
            minWidth: 500,
            idealWidth: 520,
            maxWidth: .infinity,
            minHeight: 620,
            idealHeight: 780,
            maxHeight: .infinity
        )
        .background(sheetBackground)
        .background(ProUpgradeWindowConfigurator(source: source))
    }

    func openSubscriptionManagement() {
        if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
            NSWorkspace.shared.open(url)
        }
    }

    var sheetBackground: Color {
        Color(nsColor: .windowBackgroundColor)
    }
}

extension ProUpgradePresentationModifier {
    func platformBody(content: Content) -> some View {
        content.modifier(ProUpgradeWindowPresentationHost(
            isPresented: $isPresented,
            source: source,
            storeManager: storeManager,
            serverManager: serverManager
        ))
    }
}

private struct ProUpgradeWindowPresentationHost: ViewModifier {
    @Binding var isPresented: Bool
    let source: PaywallSource
    @StateObject private var presenter: ProUpgradeWindowPresenter

    init(
        isPresented: Binding<Bool>,
        source: PaywallSource,
        storeManager: StoreManager,
        serverManager: ServerManager
    ) {
        _isPresented = isPresented
        self.source = source
        _presenter = StateObject(wrappedValue: ProUpgradeWindowPresenter(
            storeManager: storeManager,
            serverManager: serverManager
        ))
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
                if isPresented {
                    presentWindow()
                }
            }
            .onChange(of: isPresented) { shouldPresent in
                if shouldPresent {
                    presentWindow()
                } else {
                    presenter.close()
                }
            }
            .onChange(of: source) { _ in
                if isPresented {
                    presentWindow()
                }
            }
            .onDisappear {
                presenter.close()
            }
    }

    private func presentWindow() {
        presenter.show(source: source) {
            isPresented = false
        }
    }
}

var paywallTableGridColor: Color {
    Color.primary.opacity(0.13)
}

var paywallCardFillColor: Color {
    Color(nsColor: .controlBackgroundColor)
}

var paywallCardBorderColor: Color {
    Color.primary.opacity(0.16)
}

struct ProUpgradeWindowConfigurator: NSViewRepresentable {
    let source: PaywallSource

    func makeNSView(context: Context) -> WindowConfigurationView {
        WindowConfigurationView(source: source)
    }

    func updateNSView(_ nsView: WindowConfigurationView, context: Context) {
        nsView.source = source
        nsView.applyWindowConfiguration()
    }

    final class WindowConfigurationView: NSView {
        var source: PaywallSource

        init(source: PaywallSource) {
            self.source = source
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        override var intrinsicContentSize: NSSize { .zero }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyWindowConfiguration()
        }

        func applyWindowConfiguration() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                ProUpgradeWindowChrome.configure(window, setInitialSize: false, source: self.source)
            }
        }
    }
}

@MainActor
protocol ProUpgradeWindowHandling: AnyObject {
    var isVisible: Bool { get }

    func refresh(source: PaywallSource)
    func present()
    func close()
}
#endif
