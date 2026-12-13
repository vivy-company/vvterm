import XCTest
@testable import VVTerm

@MainActor
final class StoreClientFake: StoreClient {
    var loadedProducts: [StoreProduct] = []
    var purchaseResult: StorePurchaseResult = .pending
    var entitlementResult = StoreEntitlementResult.free
    var entitlementResults: [StoreEntitlementResult] = []
    var onEntitlementRequest: (() -> Void)?
    var onProductRequest: (() -> Void)?
    var onTransactionStreamTermination: (() -> Void)?
    var productsHandler: (() async throws -> [StoreProduct])?
    var purchaseHandler: ((String) async throws -> StorePurchaseResult)?
    var syncHandler: (() async throws -> Void)?
    var entitlementsHandler: (() async -> StoreEntitlementResult)?

    private(set) var events: [String] = []
    private(set) var purchasedProductIds: [String] = []
    private(set) var syncCount = 0
    private(set) var entitlementRequestCount = 0
    private(set) var productRequestCount = 0
    private(set) var transactionUpdateRequestCount = 0
    private(set) var transactionStreamTerminationCount = 0

    private var updatesContinuation: AsyncStream<StoreTransactionUpdate>.Continuation?

    func products(for identifiers: [String]) async throws -> [StoreProduct] {
        events.append("products")
        productRequestCount += 1
        onProductRequest?()
        if let productsHandler {
            return try await productsHandler()
        }
        return loadedProducts.filter { identifiers.contains($0.id) }
    }

    func purchase(productId: String) async throws -> StorePurchaseResult {
        purchasedProductIds.append(productId)
        if let purchaseHandler {
            return try await purchaseHandler(productId)
        }
        return purchaseResult
    }

    func sync() async throws {
        syncCount += 1
        if let syncHandler {
            try await syncHandler()
        }
    }

    func entitlements(subscriptionProductIds: [String]) async -> StoreEntitlementResult {
        events.append("entitlements")
        entitlementRequestCount += 1
        onEntitlementRequest?()
        if let entitlementsHandler {
            return await entitlementsHandler()
        }
        if !entitlementResults.isEmpty {
            return entitlementResults.removeFirst()
        }
        return entitlementResult
    }

    func transactionUpdates() -> AsyncStream<StoreTransactionUpdate> {
        events.append("updates")
        transactionUpdateRequestCount += 1
        return AsyncStream { continuation in
            updatesContinuation = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    transactionStreamTerminationCount += 1
                    onTransactionStreamTermination?()
                }
            }
        }
    }

    func emit(_ update: StoreTransactionUpdate) {
        updatesContinuation?.yield(update)
    }
}

@MainActor
final class StoreEntitlementGate {
    private var continuation: CheckedContinuation<StoreEntitlementResult, Never>?

    func wait() async -> StoreEntitlementResult {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resume(with result: StoreEntitlementResult) {
        continuation?.resume(returning: result)
        continuation = nil
    }
}

@MainActor
final class StoreValueGate<Value: Sendable> {
    private var entered = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var valueContinuation: CheckedContinuation<Value, Never>?

    func wait() async -> Value {
        entered = true
        let waiters = entryWaiters
        entryWaiters.removeAll()
        waiters.forEach { $0.resume() }
        return await withCheckedContinuation { continuation in
            valueContinuation = continuation
        }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { continuation in
            entryWaiters.append(continuation)
        }
    }

    func resume(with value: Value) {
        valueContinuation?.resume(returning: value)
        valueContinuation = nil
    }
}
