import SwiftUI

// MARK: - Pro Upgrade Sheet

struct ProUpgradeSheet: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var storeManager: StoreManager
    @EnvironmentObject var serverManager: ServerManager
    let source: PaywallSource
    let onDismiss: (() -> Void)?

    @State var selectedPlan: ProPlanKind = .yearly
    @State var showSuccess = false
    @State var alertInfo: AlertInfo?
    @State var showCancelSubscriptionAlert = false
    @State var showManageSubscription = false

    struct AlertInfo: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let isRestore: Bool
    }

    init(source: PaywallSource = .general, onDismiss: (() -> Void)? = nil) {
        self.source = source
        self.onDismiss = onDismiss
    }

    var body: some View {
        platformBody(
            sheetContent: sheetContent,
            source: source,
            onClose: close
        )
    }

    private var sheetContent: some View {
        platformSheetLayout(
            content: contentStack,
            footer: purchaseFooter,
            source: source
        )
        .task {
            await preparePaywall()
        }
        .onChange(of: storeManager.purchaseState) { newState in
            handlePurchaseStateChange(newState)
        }
        .onChange(of: storeManager.restoreState) { newState in
            handleRestoreStateChange(newState)
        }
        .overlay {
            if showSuccess {
                successOverlay
            }
        }
        .alert(alertInfo?.title ?? "", isPresented: .init(
            get: { alertInfo != nil },
            set: { isPresented in
                if !isPresented {
                    if alertInfo?.isRestore == true {
                        storeManager.dismissRestoreResult()
                    }
                    alertInfo = nil
                }
            }
        ), presenting: alertInfo) { info in
            Button("OK") {
                if info.isRestore {
                    storeManager.dismissRestoreResult()
                }
                alertInfo = nil
            }
        } message: { info in
            Text(info.message)
        }
        .alert(String(localized: "Cancel Subscription?"), isPresented: $showCancelSubscriptionAlert) {
            Button(String(localized: "Manage Subscription")) {
                openSubscriptionManagement()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    close()
                }
            }
            Button(String(localized: "Later"), role: .cancel) {
                close()
            }
        } message: {
            Text("You now have lifetime access. You should cancel your existing subscription to avoid being charged.")
        }
        #if os(iOS)
        .manageSubscriptionsSheetCompat(
            isPresented: $showManageSubscription,
            subscriptionGroupID: VVTermProducts.subscriptionGroupId
        )
        #endif
    }

    private var contentStack: some View {
        VStack(alignment: .leading, spacing: 18) {
            comparisonSection
            crossPlatformBenefitSection
            planSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var comparisonSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title: String(localized: "Compare plans"))

            NativeSectionCard(padding: 0) {
                ComparisonTable(rows: comparisonRows)
            }
        }
    }

    private var crossPlatformBenefitSection: some View {
        NativeSectionCard {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "macbook.and.iphone")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 30, height: 30)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(crossPlatformBenefitTitle)
                        .font(.subheadline)
                        .fontWeight(.semibold)

                    Text(crossPlatformBenefitMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
        }
    }

    private var planSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title: String(localized: "Choose a plan"))

            if availablePlans.isEmpty {
                NativeSectionCard {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading plans...")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 82)
                }
            } else {
                VStack(spacing: 12) {
                    ForEach(availablePlans) { plan in
                        if let product = product(for: plan) {
                            PlanSelectionCard(
                                presentation: presentation(for: plan, product: product),
                                isSelected: selectedPlan == plan
                            ) {
                                selectedPlan = plan
                            }
                        }
                    }
                }
            }
        }
    }

    private var purchaseFooter: some View {
        VStack(spacing: 5) {
            Button {
                if let product = selectedProduct {
                    Task { await storeManager.purchase(product) }
                }
            } label: {
                ZStack {
                    Text(subscribeButtonTitle)
                        .fontWeight(.semibold)
                        .opacity(storeManager.purchaseState == .purchasing ? 0 : 1)

                    HStack(spacing: 8) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .controlSize(.small)
                            .tint(.white)

                        Text("Processing...")
                            .fontWeight(.semibold)
                    }
                    .opacity(storeManager.purchaseState == .purchasing ? 1 : 0)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 24)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(selectedProduct == nil || storeManager.accessState == .checking)
            .allowsHitTesting(storeManager.purchaseState != .purchasing)
            .accessibilityLabel(selectedPresentation?.purchaseButtonAccessibilityLabel ?? subscribeButtonTitle)

            footerSupportRow

            Text(selectedPresentation?.renewalDisclosure ?? String(localized: "Auto-renews until canceled."))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 4)
        #if os(macOS)
        .overlay(alignment: .top) {
            Divider()
                .opacity(0.55)
        }
        .background(sheetBackground)
        #else
        .background(.bar)
        #endif
    }

    private var footerSupportRow: some View {
        HStack(spacing: 6) {
            restoreButton

            Text(verbatim: "•")
                .foregroundStyle(.tertiary)

            legalLink(title: "Terms", url: "https://vvterm.com/terms")

            Text(verbatim: "•")
                .foregroundStyle(.tertiary)

            legalLink(title: "Privacy", url: "https://vvterm.com/privacy")

            Text(verbatim: "•")
                .foregroundStyle(.tertiary)

            legalLink(title: "Refund", url: "https://vvterm.com/refund")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    private var restoreButton: some View {
        Button {
            Task { await storeManager.restorePurchases() }
        } label: {
            HStack(spacing: 8) {
                if storeManager.restoreState == .restoring {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .scaleEffect(0.85)
                } else {
                    Image(systemName: "arrow.clockwise.circle")
                        .imageScale(.small)
                }
                Text(storeManager.restoreState == .restoring
                     ? String(localized: "Restoring...")
                     : String(localized: "Restore Purchases"))
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .disabled(storeManager.restoreState == .restoring)
    }
}
