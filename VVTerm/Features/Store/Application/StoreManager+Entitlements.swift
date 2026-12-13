import Foundation
import Combine
import os.log

extension StoreManager {
    // MARK: - Restore Purchases

    func restorePurchases() async {
        let operationID = UUID()
        restoreOperationID = operationID
        defer {
            if restoreOperationID == operationID {
                restoreOperationID = nil
            }
        }
        restoreState = .restoring
        logger.info("Restoring purchases")
        do {
            try await client.sync()
            guard restoreOperationID == operationID else { return }
            await checkEntitlements()
            guard restoreOperationID == operationID else { return }
            applyRestoreResult(hasAccess: isPro)
        } catch {
            guard restoreOperationID == operationID else { return }
            restoreState = .failed(error.localizedDescription)
            logger.error("Failed to restore purchases: \(error.localizedDescription)")
        }
    }

    // MARK: - Check Entitlements

    func checkEntitlements() async {
        let operationID = UUID()
        entitlementOperationID = operationID
        let result = await client.entitlements(
            subscriptionProductIds: Self.subscriptionProductIds
        )
        guard !Task.isCancelled else {
            if entitlementOperationID == operationID {
                entitlementOperationID = nil
            }
            return
        }
        guard entitlementOperationID == operationID else { return }
        applyEntitlementResult(result)
        entitlementOperationID = nil
    }

    func dismissRestoreResult() {
        guard restoreState != .restoring else { return }
        restoreState = .idle
    }

    func applyStartupEntitlementResult(
        _ result: StoreEntitlementResult,
        token: StartupToken,
        operationID: UUID
    ) {
        guard startupToken === token, entitlementOperationID == operationID else { return }
        applyEntitlementResult(result)
        entitlementOperationID = nil
    }

    func applyStartupProducts(
        _ products: [StoreProduct]?,
        token: StartupToken,
        operationID: UUID
    ) {
        guard startupToken === token, productOperationID == operationID else { return }
        if let products {
            self.products = products
        }
        productOperationID = nil
    }

    private func applyEntitlementResult(_ result: StoreEntitlementResult) {
        let hasLifetime = result.verifiedProductIds.contains(VVTermProducts.proLifetime)
        let hasVerifiedSubscription = result.verifiedProductIds.contains(VVTermProducts.proMonthly)
            || result.verifiedProductIds.contains(VVTermProducts.proYearly)
        let hasRecoverableSubscription = result.subscriptionEntitlements.contains {
            $0.isVerified && ($0.state == .inBillingRetryPeriod || $0.state == .inGracePeriod)
        }

        applyEntitlements(
            hasAccess: hasLifetime || hasVerifiedSubscription || hasRecoverableSubscription,
            hasLifetime: hasLifetime,
            status: result.subscriptionStatus
        )
    }

    // MARK: - Transaction Listener

    func startTransactionListener() {
        guard updateListenerTask == nil else { return }
        let updates = client.transactionUpdates()
        let token = TransactionListenerToken()
        transactionListenerToken = token
        let client = self.client
        let logger = self.logger
        updateListenerTask = Task { [weak self, client, logger, token] in
            for await update in updates {
                guard !Task.isCancelled else { return }
                switch update {
                case .verified:
                    guard let self else { return }
                    let operationID = UUID()
                    self.entitlementOperationID = operationID
                    let result = await client.entitlements(
                        subscriptionProductIds: Self.subscriptionProductIds
                    )
                    guard !Task.isCancelled else { return }
                    self.applyTransactionEntitlementResult(
                        result,
                        token: token,
                        operationID: operationID
                    )
                case .unverified(let productId):
                    logger.error(
                        "Ignored unverified StoreKit update for product \(productId, privacy: .public)"
                    )
                }
            }
        }
    }

    private func applyTransactionEntitlementResult(
        _ result: StoreEntitlementResult,
        token: TransactionListenerToken,
        operationID: UUID
    ) {
        guard transactionListenerToken === token,
              entitlementOperationID == operationID else { return }
        applyEntitlementResult(result)
        entitlementOperationID = nil
    }

    // MARK: - Subscription Info

    var subscriptionExpirationDate: Date? {
        subscriptionStatus?.expirationDate
    }

    var isSubscriptionActive: Bool {
        guard let status = subscriptionStatus else { return isLifetime }
        return status.state == .subscribed || status.state == .inGracePeriod
    }

    var hasActiveSubscriptionWithLifetime: Bool {
        guard isLifetime, let status = subscriptionStatus else { return false }
        return status.state == .subscribed || status.state == .inGracePeriod
    }

    func applyIdlePurchaseState(logMessage: String) {
        purchaseState = .idle
        logger.info("\(logMessage)")
    }

    private func applyRestoreResult(hasAccess: Bool) {
        restoreState = .restored(hasAccess: hasAccess)
        logger.info("Purchases restored")
    }

    private func applyEntitlements(
        hasAccess: Bool,
        hasLifetime: Bool,
        status: StoreSubscriptionStatus?
    ) {
        entitlementSnapshot = StoreEntitlementSnapshot(
            accessState: hasAccess ? .pro : .free,
            hasLifetimeAccess: hasLifetime,
            subscriptionStatus: status
        )
        logger.info("Entitlements checked: isPro=\(hasAccess), isLifetime=\(hasLifetime)")
    }

    static let subscriptionProductIds = [
        VVTermProducts.proMonthly,
        VVTermProducts.proYearly
    ]
}
