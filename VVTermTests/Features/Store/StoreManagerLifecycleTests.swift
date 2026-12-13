import XCTest
@testable import VVTerm

@MainActor
final class StoreManagerLifecycleTests: XCTestCase {
    let monthlyProduct = StoreProduct(
        id: VVTermProducts.proMonthly,
        displayName: "Monthly",
        displayPrice: "$6.49"
    )

    func testVerifiedPurchaseRefreshesEntitlementsAndCompletesPurchase() async {
        let client = StoreClientFake()
        client.purchaseResult = .verified(productId: VVTermProducts.proMonthly)
        client.entitlementResult = entitlementResult(productIds: [VVTermProducts.proMonthly])
        let manager = makeManager(client)

        await manager.purchase(monthlyProduct)

        XCTAssertEqual(manager.purchaseState, .purchased)
        XCTAssertEqual(manager.lastPurchasedProductId, VVTermProducts.proMonthly)
        XCTAssertTrue(manager.isPro)
        XCTAssertEqual(client.purchasedProductIds, [VVTermProducts.proMonthly])
        XCTAssertEqual(client.entitlementRequestCount, 1)
    }

    func testLatePurchaseResultCannotOverwriteANewerPurchase() async {
        let client = StoreClientFake()
        let firstGate = StoreValueGate<StorePurchaseResult>()
        let secondGate = StoreValueGate<StorePurchaseResult>()
        var purchaseIndex = 0
        client.purchaseHandler = { _ in
            let index = purchaseIndex
            purchaseIndex += 1
            return await (index == 0 ? firstGate : secondGate).wait()
        }
        let manager = makeManager(client)

        let firstPurchase = Task { await manager.purchase(monthlyProduct) }
        await firstGate.waitUntilEntered()
        let secondPurchase = Task { await manager.purchase(monthlyProduct) }
        await secondGate.waitUntilEntered()

        secondGate.resume(with: .pending)
        await secondPurchase.value
        firstGate.resume(with: .verified(productId: VVTermProducts.proMonthly))
        await firstPurchase.value

        XCTAssertEqual(manager.purchaseState, .idle)
        XCTAssertNil(manager.lastPurchasedProductId)
        XCTAssertEqual(client.entitlementRequestCount, 0)
    }

    func testUnverifiedPurchaseFailsWithoutGrantingAccess() async {
        let client = StoreClientFake()
        client.purchaseResult = .unverified(productId: VVTermProducts.proMonthly)
        let manager = makeManager(client)

        await manager.purchase(monthlyProduct)

        XCTAssertEqual(
            manager.purchaseState,
            .failed(StoreError.verificationFailed.localizedDescription)
        )
        XCTAssertNil(manager.lastPurchasedProductId)
        XCTAssertFalse(manager.isPro)
        XCTAssertEqual(client.entitlementRequestCount, 0)
    }

    func testUserCancelledPurchaseReturnsToIdle() async {
        let client = StoreClientFake()
        client.purchaseResult = .userCancelled
        let manager = makeManager(client)

        await manager.purchase(monthlyProduct)

        XCTAssertEqual(manager.purchaseState, .idle)
        XCTAssertNil(manager.lastPurchasedProductId)
        XCTAssertEqual(client.entitlementRequestCount, 0)
    }

    func testPendingPurchaseReturnsToIdleWithoutGrantingAccess() async {
        let client = StoreClientFake()
        client.purchaseResult = .pending
        let manager = makeManager(client)

        await manager.purchase(monthlyProduct)

        XCTAssertEqual(manager.purchaseState, .idle)
        XCTAssertFalse(manager.isPro)
        XCTAssertEqual(client.entitlementRequestCount, 0)
    }

    func testRestoreSyncsAndAppliesLifetimeEntitlement() async {
        let client = StoreClientFake()
        client.entitlementResult = entitlementResult(productIds: [VVTermProducts.proLifetime])
        let manager = makeManager(client)

        await manager.restorePurchases()

        XCTAssertEqual(client.syncCount, 1)
        XCTAssertEqual(manager.restoreState, .restored(hasAccess: true))
        XCTAssertTrue(manager.isPro)
        XCTAssertTrue(manager.isLifetime)
        manager.dismissRestoreResult()
        XCTAssertEqual(manager.restoreState, .idle)
    }

    func testLateRestoreCannotOverwriteANewerRestore() async {
        let client = StoreClientFake()
        let firstGate = StoreValueGate<Void>()
        let secondGate = StoreValueGate<Void>()
        var syncIndex = 0
        client.syncHandler = {
            let index = syncIndex
            syncIndex += 1
            await (index == 0 ? firstGate : secondGate).wait()
        }
        let manager = makeManager(client)

        let firstRestore = Task { await manager.restorePurchases() }
        await firstGate.waitUntilEntered()
        let secondRestore = Task { await manager.restorePurchases() }
        await secondGate.waitUntilEntered()

        secondGate.resume(with: ())
        await secondRestore.value
        firstGate.resume(with: ())
        await firstRestore.value

        XCTAssertEqual(client.syncCount, 2)
        XCTAssertEqual(client.entitlementRequestCount, 1)
        XCTAssertEqual(manager.restoreState, .restored(hasAccess: false))
    }

    func testLateEntitlementResultCannotOverwriteANewerCheck() async {
        let client = StoreClientFake()
        let firstGate = StoreValueGate<StoreEntitlementResult>()
        let secondGate = StoreValueGate<StoreEntitlementResult>()
        var requestIndex = 0
        client.entitlementsHandler = {
            let index = requestIndex
            requestIndex += 1
            return await (index == 0 ? firstGate : secondGate).wait()
        }
        let manager = makeManager(client)

        let firstCheck = Task { await manager.checkEntitlements() }
        await firstGate.waitUntilEntered()
        let secondCheck = Task { await manager.checkEntitlements() }
        await secondGate.waitUntilEntered()

        secondGate.resume(with: .free)
        await secondCheck.value
        firstGate.resume(with: entitlementResult(productIds: [VVTermProducts.proLifetime]))
        await firstCheck.value

        XCTAssertEqual(manager.accessState, .free)
        XCTAssertFalse(manager.isPro)
    }

    func testVerifiedGraceAndBillingRetryStatesKeepAccess() async {
        for state in [StoreSubscriptionState.inGracePeriod, .inBillingRetryPeriod] {
            let client = StoreClientFake()
            client.entitlementResult = StoreEntitlementResult(
                verifiedProductIds: [],
                subscriptionEntitlements: [
                    StoreSubscriptionEntitlement(state: state, isVerified: true)
                ],
                subscriptionStatus: nil
            )
            let manager = makeManager(client)

            await manager.checkEntitlements()

            XCTAssertTrue(manager.isPro, "Expected access for \(state)")
            XCTAssertFalse(manager.isLifetime)
        }
    }

    func testUnverifiedRecoverableSubscriptionStateDoesNotGrantAccess() async {
        let client = StoreClientFake()
        client.entitlementResult = StoreEntitlementResult(
            verifiedProductIds: [],
            subscriptionEntitlements: [
                StoreSubscriptionEntitlement(state: .inGracePeriod, isVerified: false)
            ],
            subscriptionStatus: nil
        )
        let manager = makeManager(client)

        await manager.checkEntitlements()

        XCTAssertFalse(manager.isPro)
    }

    func testUnknownPurchaseReturnsToIdleWithoutRefreshingEntitlements() async {
        let client = StoreClientFake()
        client.purchaseResult = .unknown
        let manager = makeManager(client)

        await manager.purchase(monthlyProduct)

        XCTAssertEqual(manager.purchaseState, .idle)
        XCTAssertEqual(client.entitlementRequestCount, 0)
    }

    func testProductLoadingFailureStillGrantsMonthlyAccess() async {
        await assertProductLoadingFailureStillGrantsAccess(
            productID: VVTermProducts.proMonthly,
            expectsLifetime: false
        )
    }

    func testProductLoadingFailureStillGrantsLifetimeAccess() async {
        await assertProductLoadingFailureStillGrantsAccess(
            productID: VVTermProducts.proLifetime,
            expectsLifetime: true
        )
    }

    func testProductLoadingFailureAppliesFreeOnlyAfterEntitlementsResolve() async {
        let client = StoreClientFake()
        let productRetriesFinished = expectation(description: "All product retries finished")
        let entitlementStarted = expectation(description: "Entitlement request started")
        let entitlementReturned = expectation(description: "Entitlement request returned")
        let gate = StoreEntitlementGate()
        client.productsHandler = { throw StoreProductLoadFailure.unavailable }
        client.onProductRequest = {
            if client.productRequestCount == 3 {
                productRetriesFinished.fulfill()
            }
        }
        client.entitlementsHandler = {
            entitlementStarted.fulfill()
            let result = await gate.wait()
            entitlementReturned.fulfill()
            return result
        }
        let manager = makeManager(client)

        manager.start()
        await fulfillment(of: [entitlementStarted, productRetriesFinished], timeout: 5)

        XCTAssertEqual(manager.accessState, .checking)
        XCTAssertTrue(manager.allowsProFeatures)

        gate.resume(with: .free)
        await fulfillment(of: [entitlementReturned], timeout: 1)
        await Task.yield()

        XCTAssertEqual(manager.accessState, .free)
        XCTAssertFalse(manager.allowsProFeatures)
        manager.stop()
    }
}
