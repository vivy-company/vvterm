import Foundation
import Combine
import os.log

nonisolated enum StoreAccessState: Equatable, Sendable {
    case checking
    case free
    case pro
}

nonisolated struct StoreEntitlementSnapshot: Equatable, Sendable {
    static let checking = StoreEntitlementSnapshot(
        accessState: .checking,
        hasLifetimeAccess: false,
        subscriptionStatus: nil
    )

    static let free = StoreEntitlementSnapshot(
        accessState: .free,
        hasLifetimeAccess: false,
        subscriptionStatus: nil
    )

    let accessState: StoreAccessState
    let hasLifetimeAccess: Bool
    let subscriptionStatus: StoreSubscriptionStatus?

    var hasStoreAccess: Bool {
        accessState == .pro
    }
}

// MARK: - Store Manager

@MainActor
final class StoreManager: ObservableObject {
    final class StartupToken {}
    final class TransactionListenerToken {}

    @Published var entitlementSnapshot = StoreEntitlementSnapshot.checking
    @Published var products: [StoreProduct] = []
    @Published var purchaseState: PurchaseState = .idle
    @Published var restoreState: RestoreState = .idle
    @Published private(set) var lastPurchasedProductId: String?

    private var startupTask: Task<Void, Never>?
    private(set) var startupToken: StartupToken?
    var updateListenerTask: Task<Void, Never>?
    var transactionListenerToken: TransactionListenerToken?
    var productOperationID: UUID?
    var entitlementOperationID: UUID?
    private var purchaseOperationID: UUID?
    var restoreOperationID: UUID?
    let client: any StoreClient
    private let effects: StoreManagerEffects
    let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "app.vivy.VVTerm",
        category: "Store"
    )

    var isPro: Bool {
        entitlementSnapshot.hasStoreAccess
    }

    var accessState: StoreAccessState {
        entitlementSnapshot.accessState
    }

    /// Do not enforce Free limits before StoreKit resolves entitlements.
    var allowsProFeatures: Bool {
        accessState != .free
    }

    var isLifetime: Bool {
        entitlementSnapshot.hasLifetimeAccess
    }

    var subscriptionStatus: StoreSubscriptionStatus? {
        entitlementSnapshot.subscriptionStatus
    }

    // MARK: - Sorted Products

    var monthlyProduct: StoreProduct? {
        products.first { $0.id == VVTermProducts.proMonthly }
    }

    var yearlyProduct: StoreProduct? {
        products.first { $0.id == VVTermProducts.proYearly }
    }

    var lifetimeProduct: StoreProduct? {
        products.first { $0.id == VVTermProducts.proLifetime }
    }

    // MARK: - Initialization

    init(
        client: any StoreClient,
        effects: StoreManagerEffects
    ) {
        self.client = client
        self.effects = effects
    }

    func start() {
        guard startupTask == nil, updateListenerTask == nil else { return }
        startTransactionListener()
        let token = StartupToken()
        startupToken = token
        let productOperationID = UUID()
        self.productOperationID = productOperationID
        let entitlementOperationID = UUID()
        self.entitlementOperationID = entitlementOperationID
        let client = self.client
        let logger = self.logger
        startupTask = Task { [weak self, client, logger, token] in
            let loadedProducts = await Self.loadProducts(using: client, logger: logger)
            guard !Task.isCancelled else { return }
            self?.applyStartupProducts(
                loadedProducts,
                token: token,
                operationID: productOperationID
            )

            let result = await client.entitlements(
                subscriptionProductIds: Self.subscriptionProductIds
            )
            guard !Task.isCancelled else { return }
            self?.applyStartupEntitlementResult(
                result,
                token: token,
                operationID: entitlementOperationID
            )
        }
    }

    func stop() {
        startupToken = nil
        transactionListenerToken = nil
        productOperationID = nil
        entitlementOperationID = nil
        purchaseOperationID = nil
        restoreOperationID = nil
        startupTask?.cancel()
        updateListenerTask?.cancel()
        startupTask = nil
        updateListenerTask = nil
    }

    deinit {
        startupTask?.cancel()
        updateListenerTask?.cancel()
    }

    // MARK: - Load Products

    func loadProducts() async {
        let operationID = UUID()
        productOperationID = operationID
        guard let loadedProducts = await Self.loadProducts(using: client, logger: logger) else {
            if productOperationID == operationID {
                productOperationID = nil
            }
            return
        }
        guard productOperationID == operationID else { return }
        products = loadedProducts
        productOperationID = nil
    }

    private static func loadProducts(
        using client: any StoreClient,
        logger: Logger
    ) async -> [StoreProduct]? {
        let maxRetries = 3
        for attempt in 0..<maxRetries {
            do {
                let products = try await client.products(for: VVTermProducts.allProducts)
                try Task.checkCancellation()
                logger.info("Loaded \(products.count) products")
                return products
            } catch is CancellationError {
                return nil
            } catch {
                logger.error("Failed to load products (attempt \(attempt + 1)/\(maxRetries)): \(error.localizedDescription)")
                if attempt < maxRetries - 1 {
                    do {
                        try await Task.sleep(
                            nanoseconds: UInt64(pow(2.0, Double(attempt))) * 1_000_000_000
                        )
                    } catch {
                        return nil
                    }
                }
            }
        }
        return nil
    }

    // MARK: - Paywall Presentation

    func notePaywallPresented() {
        effects.notePaywallPresented()
    }

    func requestReviewAfterPurchase() {
        effects.requestReviewAfterPurchase()
    }

    // MARK: - Purchase

    func purchase(_ product: StoreProduct) async {
        let operationID = UUID()
        purchaseOperationID = operationID
        defer {
            if purchaseOperationID == operationID {
                purchaseOperationID = nil
            }
        }
        purchaseState = .purchasing
        lastPurchasedProductId = nil
        logger.info("Purchasing \(product.id)")

        do {
            let result = try await client.purchase(productId: product.id)
            guard purchaseOperationID == operationID else { return }

            switch result {
            case .verified:
                await checkEntitlements()
                guard purchaseOperationID == operationID else { return }
                lastPurchasedProductId = product.id
                purchaseState = .purchased
                logger.info("Purchase successful: \(product.id)")

            case .unverified(let productId):
                logger.error(
                    "StoreKit transaction verification failed for product \(productId, privacy: .public)"
                )
                throw StoreError.verificationFailed

            case .userCancelled:
                applyIdlePurchaseState(logMessage: "Purchase cancelled by user")

            case .pending:
                applyIdlePurchaseState(logMessage: "Purchase pending")

            case .unknown:
                purchaseState = .idle
            }
        } catch {
            guard purchaseOperationID == operationID else { return }
            purchaseState = .failed(error.localizedDescription)
            logger.error("Purchase failed: \(error.localizedDescription)")
        }
    }
}
