import SwiftUI

extension ProUpgradeSheet {
    // MARK: - Success Overlay

    var successOverlay: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.green)

                Text("Welcome to Pro")
                    .font(.title3)
                    .fontWeight(.semibold)

                Text("You now have unlimited access.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(24)
        }
        .transition(.opacity)
    }

    // MARK: - Products

    var availablePlans: [ProPlanKind] {
        ProPlanKind.displayOrder.filter { product(for: $0) != nil }
    }

    var selectedProduct: StoreProduct? {
        product(for: selectedPlan)
    }

    var selectedPresentation: ProPlanPresentation? {
        selectedProduct.map { presentation(for: selectedPlan, product: $0) }
    }

    private var defaultPlan: ProPlanKind {
        if storeManager.yearlyProduct != nil { return .yearly }
        if storeManager.monthlyProduct != nil { return .monthly }
        if storeManager.lifetimeProduct != nil { return .lifetime }
        return .yearly
    }

    func product(for plan: ProPlanKind) -> StoreProduct? {
        switch plan {
        case .monthly:
            return storeManager.monthlyProduct
        case .yearly:
            return storeManager.yearlyProduct
        case .lifetime:
            return storeManager.lifetimeProduct
        }
    }

    func presentation(for plan: ProPlanKind, product: StoreProduct) -> ProPlanPresentation {
        ProPlanPresentation(
            plan: plan,
            displayPrice: product.displayPrice,
            introductoryOfferState: product.introductoryOfferState
        )
    }

    func preparePaywall() async {
        storeManager.notePaywallPresented()
        await storeManager.loadProducts()
        guard !Task.isCancelled else { return }
        selectedPlan = defaultPlan
    }

    var crossPlatformBenefitTitle: String {
        #if os(macOS)
        return String(localized: "Also on iPhone and iPad")
        #else
        return String(localized: "Also on Mac")
        #endif
    }

    var crossPlatformBenefitMessage: String {
        String(localized: "One Pro purchase works on iPhone, iPad, and Mac with the same Apple ID.")
    }

    var subscribeButtonTitle: String {
        selectedPresentation?.purchaseButtonTitle ?? String(localized: "Select a Plan")
    }

    // MARK: - Comparison

    var comparisonRows: [ComparisonFeature] {
        [
            ComparisonFeature(
                icon: "server.rack",
                title: String(localized: "Servers"),
                free: .number(String(serverManager.freeServerLimit)),
                pro: .unlimited(accessibilityLabel: String(localized: "Unlimited servers"))
            ),
            ComparisonFeature(
                icon: "square.stack.3d.up",
                title: String(localized: "Workspaces"),
                free: .number(String(FreeTierLimits.maxWorkspaces)),
                pro: .unlimited(accessibilityLabel: String(localized: "Unlimited workspaces"))
            ),
            ComparisonFeature(
                icon: "rectangle.stack",
                title: String(localized: "Connections"),
                free: .number(String(FreeTierLimits.maxTabs)),
                pro: .unlimited(accessibilityLabel: String(localized: "Multiple connections"))
            ),
            ComparisonFeature(
                icon: "doc.on.doc",
                title: String(localized: "File tabs"),
                free: .number("1"),
                pro: .unlimited(accessibilityLabel: String(localized: "Multiple file tabs"))
            ),
            ComparisonFeature(
                icon: "command",
                title: String(localized: "Custom actions"),
                free: .number(String(FreeTierLimits.maxCustomActions)),
                pro: .unlimited(accessibilityLabel: String(localized: "Unlimited custom actions"))
            ),
            ComparisonFeature(
                icon: "app",
                title: String(localized: "App icons"),
                free: .number(String(AppIcon.Collection.vvterm.icons.count)),
                pro: .number(String(AppIcon.allCases.count))
            ),
            ComparisonFeature(
                icon: "rectangle.split.2x1",
                title: String(localized: "Split panes"),
                free: .notIncluded(accessibilityLabel: String(localized: "Split panes not included on Free")),
                pro: .included(accessibilityLabel: String(localized: "Split panes included on Pro"))
            ),
            ComparisonFeature(
                icon: "circle.grid.2x2",
                title: String(localized: "Radial Control"),
                free: .notIncluded(
                    accessibilityLabel: String(
                        localized: "Upgrade to Pro to use Radial Control and customize floating actions."
                    )
                ),
                pro: .included(accessibilityLabel: String(localized: "Included"))
            ),
            ComparisonFeature(
                icon: "textformat",
                title: String(localized: "Custom Fonts"),
                free: .notIncluded(
                    accessibilityLabel: String(localized: "Custom and CJK fonts require Pro.")
                ),
                pro: .included(accessibilityLabel: String(localized: "Included"))
            ),
            ComparisonFeature(
                icon: "terminal",
                title: String(localized: "SSH terminal"),
                free: .included(accessibilityLabel: String(localized: "SSH terminal included on Free")),
                pro: .included(accessibilityLabel: String(localized: "SSH terminal included on Pro"))
            ),
            ComparisonFeature(
                icon: "folder",
                title: String(localized: "SFTP browser"),
                free: .included(accessibilityLabel: String(localized: "SFTP browser included on Free")),
                pro: .included(accessibilityLabel: String(localized: "SFTP browser included on Pro"))
            ),
            ComparisonFeature(
                icon: "icloud",
                title: String(localized: "iCloud sync"),
                free: .included(accessibilityLabel: String(localized: "iCloud sync included on Free")),
                pro: .included(accessibilityLabel: String(localized: "iCloud sync included on Pro"))
            ),
            ComparisonFeature(
                icon: "chart.bar.xaxis",
                title: String(localized: "Server stats"),
                free: .included(accessibilityLabel: String(localized: "Server stats included on Free")),
                pro: .included(accessibilityLabel: String(localized: "Server stats included on Pro"))
            ),
            ComparisonFeature(
                icon: "shippingbox",
                title: String(localized: "Docker monitoring"),
                free: .notIncluded(accessibilityLabel: String(localized: "Docker monitoring not included on Free")),
                pro: .included(accessibilityLabel: String(localized: "Docker monitoring included on Pro"))
            ),
            ComparisonFeature(
                icon: "character.book.closed",
                title: String(localized: "CJK Font"),
                free: .text(String(localized: "Automatic"), emphasized: false),
                pro: .text(String(localized: "Custom"), emphasized: true)
            ),
            ComparisonFeature(
                icon: "paintbrush",
                title: String(localized: "Environments"),
                free: .text(String(localized: "Built-in"), emphasized: false),
                pro: .text(String(localized: "Custom"), emphasized: true)
            )
        ]
    }

    // MARK: - State Change Handlers

    func handlePurchaseStateChange(_ newState: PurchaseState) {
        switch newState {
        case .purchased:
            withAnimation(.easeInOut(duration: 0.3)) {
                showSuccess = true
            }
            if storeManager.lastPurchasedProductId == VVTermProducts.proLifetime,
               storeManager.hasActiveSubscriptionWithLifetime {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    showSuccess = false
                    showCancelSubscriptionAlert = true
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    close()
                    storeManager.requestReviewAfterPurchase()
                }
            }
        case .failed(let message):
            alertInfo = AlertInfo(
                title: String(localized: "Purchase Failed"),
                message: message,
                isRestore: false
            )
        default:
            break
        }
    }

    func handleRestoreStateChange(_ newState: RestoreState) {
        switch newState {
        case .restored(let hasAccess):
            alertInfo = AlertInfo(
                title: String(localized: "Restore Purchases"),
                message: hasAccess
                    ? String(localized: "Your purchases have been restored.")
                    : String(localized: "No active purchases were found for this Apple ID."),
                isRestore: true
            )
        case .failed(let message):
            alertInfo = AlertInfo(
                title: String(localized: "Restore Failed"),
                message: message,
                isRestore: true
            )
        default:
            break
        }
    }

    func sectionHeader(title: String, subtitle: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.headline)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func legalLink(title: LocalizedStringKey, url: String) -> some View {
        Link(destination: URL(string: url)!) {
            Text(title)
                .underline()
                .padding(.vertical, 6)
                .padding(.horizontal, 2)
                .contentShape(Rectangle())
        }
    }

    func close() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }
}

extension View {
    func proUpgradePresentation(isPresented: Binding<Bool>, source: PaywallSource = .general) -> some View {
        modifier(ProUpgradePresentationModifier(isPresented: isPresented, source: source))
    }
}
