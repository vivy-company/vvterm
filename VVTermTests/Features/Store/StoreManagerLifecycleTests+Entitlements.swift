import XCTest
@testable import VVTerm

extension StoreManagerLifecycleTests {
    func testStartRunsProductsAndEntitlementsOnceAndCreatesOneListener() async {
        let client = StoreClientFake()
        client.loadedProducts = [monthlyProduct]
        client.entitlementResult = entitlementResult(productIds: [VVTermProducts.proMonthly])
        let started = expectation(description: "Startup completed")
        client.onEntitlementRequest = { started.fulfill() }
        let manager = makeManager(client)

        manager.start()
        manager.start()
        await fulfillment(of: [started], timeout: 1)
        await Task.yield()

        XCTAssertEqual(manager.products, [monthlyProduct])
        XCTAssertTrue(manager.isPro)
        XCTAssertEqual(client.events, ["updates", "products", "entitlements"])
        XCTAssertEqual(client.productRequestCount, 1)
        XCTAssertEqual(client.entitlementRequestCount, 1)
        XCTAssertEqual(client.transactionUpdateRequestCount, 1)
        manager.stop()
    }

    func testStartLoadsProductsBeforeRecoveringSubscriptionEntitlements() async {
        let client = StoreClientFake()
        let productGate = StoreValueGate<[StoreProduct]>()
        let entitlementStarted = expectation(description: "Entitlement request started")
        client.productsHandler = {
            await productGate.wait()
        }
        client.entitlementResult = StoreEntitlementResult(
            verifiedProductIds: [],
            subscriptionEntitlements: [
                StoreSubscriptionEntitlement(
                    state: .inBillingRetryPeriod,
                    isVerified: true
                )
            ],
            subscriptionStatus: nil
        )
        client.onEntitlementRequest = { entitlementStarted.fulfill() }
        let manager = makeManager(client)

        manager.start()
        await productGate.waitUntilEntered()

        XCTAssertEqual(client.entitlementRequestCount, 0)
        XCTAssertEqual(manager.accessState, .checking)

        productGate.resume(with: [monthlyProduct])
        await fulfillment(of: [entitlementStarted], timeout: 1)
        await Task.yield()

        XCTAssertEqual(client.events, ["updates", "products", "entitlements"])
        XCTAssertEqual(manager.products, [monthlyProduct])
        XCTAssertEqual(manager.accessState, .pro)
        manager.stop()
    }

    func testUnverifiedUpdateIsIgnoredBeforeVerifiedUpdateRefreshesEntitlements() async {
        let client = StoreClientFake()
        client.entitlementResults = [
            .free,
            entitlementResult(productIds: [VVTermProducts.proMonthly])
        ]
        let startup = expectation(description: "Startup entitlements checked")
        let update = expectation(description: "Update entitlements checked")
        client.onEntitlementRequest = {
            if client.entitlementRequestCount == 1 {
                startup.fulfill()
            } else if client.entitlementRequestCount == 2 {
                update.fulfill()
            }
        }
        let manager = makeManager(client)

        manager.start()
        await fulfillment(of: [startup], timeout: 1)
        client.emit(.unverified(productId: VVTermProducts.proMonthly))
        client.emit(.verified(productId: VVTermProducts.proMonthly))
        await fulfillment(of: [update], timeout: 1)
        await Task.yield()

        XCTAssertTrue(manager.isPro)
        XCTAssertEqual(client.entitlementRequestCount, 2)
        manager.stop()
    }

    func testStopCancelsTransactionStream() async {
        let client = StoreClientFake()
        let terminated = expectation(description: "Transaction stream terminated")
        client.onTransactionStreamTermination = { terminated.fulfill() }
        let manager = makeManager(client)

        manager.start()
        manager.stop()
        await fulfillment(of: [terminated], timeout: 1)

        XCTAssertEqual(client.transactionStreamTerminationCount, 1)
    }

    func testStopRejectsLateEntitlementResultFromVerifiedUpdate() async {
        let client = StoreClientFake()
        let startupCompleted = expectation(description: "Startup completed")
        client.onEntitlementRequest = { startupCompleted.fulfill() }
        let manager = makeManager(client)

        manager.start()
        await fulfillment(of: [startupCompleted], timeout: 1)
        await Task.yield()
        client.onEntitlementRequest = nil
        XCTAssertFalse(manager.isPro)

        let gate = StoreEntitlementGate()
        let updateStarted = expectation(description: "Update entitlement request started")
        let updateReturned = expectation(description: "Update entitlement request returned")
        client.entitlementsHandler = {
            updateStarted.fulfill()
            let result = await gate.wait()
            updateReturned.fulfill()
            return result
        }

        client.emit(.verified(productId: VVTermProducts.proMonthly))
        await fulfillment(of: [updateStarted], timeout: 1)
        manager.stop()
        gate.resume(with: entitlementResult(productIds: [VVTermProducts.proMonthly]))
        await fulfillment(of: [updateReturned], timeout: 1)
        await Task.yield()

        XCTAssertFalse(manager.isPro)
    }

    func testStopRejectsLateStartupEntitlementResult() async {
        let client = StoreClientFake()
        let entitlementStarted = expectation(description: "Startup entitlement request started")
        let entitlementReturned = expectation(description: "Startup entitlement request returned")
        let gate = StoreEntitlementGate()
        client.entitlementsHandler = {
            entitlementStarted.fulfill()
            let result = await gate.wait()
            entitlementReturned.fulfill()
            return result
        }
        let manager = makeManager(client)

        manager.start()
        await fulfillment(of: [entitlementStarted], timeout: 1)
        XCTAssertEqual(manager.accessState, .checking)
        manager.stop()
        gate.resume(with: entitlementResult(productIds: [VVTermProducts.proMonthly]))
        await fulfillment(of: [entitlementReturned], timeout: 1)
        await Task.yield()

        XCTAssertEqual(manager.accessState, .checking)
    }

    func testOwnerReleaseCancelsStartupAndTransactionStream() async {
        let client = StoreClientFake()
        let productLoadStarted = expectation(description: "Product load started")
        let productLoadCancelled = expectation(description: "Product load cancelled")
        let streamTerminated = expectation(description: "Transaction stream terminated")
        client.productsHandler = {
            productLoadStarted.fulfill()
            do {
                try await Task.sleep(nanoseconds: 60_000_000_000)
                return []
            } catch {
                productLoadCancelled.fulfill()
                throw CancellationError()
            }
        }
        client.onTransactionStreamTermination = { streamTerminated.fulfill() }
        var manager: StoreManager? = makeManager(client)
        weak var weakManager = manager

        manager?.start()
        await fulfillment(of: [productLoadStarted], timeout: 1)
        manager = nil
        await fulfillment(
            of: [productLoadCancelled, streamTerminated],
            timeout: 1
        )

        XCTAssertNil(weakManager)
    }

    func testOwnerReleaseAfterStartupCompletesTerminatesTransactionStream() async {
        let client = StoreClientFake()
        client.loadedProducts = [monthlyProduct]
        client.entitlementResult = entitlementResult(
            productIds: [VVTermProducts.proMonthly]
        )
        let startupCompleted = expectation(description: "Startup completed")
        let streamTerminated = expectation(description: "Transaction stream terminated")
        client.onEntitlementRequest = { startupCompleted.fulfill() }
        client.onTransactionStreamTermination = { streamTerminated.fulfill() }
        var manager: StoreManager? = makeManager(client)
        weak var weakManager = manager

        manager?.start()
        await fulfillment(of: [startupCompleted], timeout: 1)
        await Task.yield()
        XCTAssertTrue(manager?.isPro == true)
        manager = nil
        await fulfillment(of: [streamTerminated], timeout: 1)

        XCTAssertNil(weakManager)
        XCTAssertEqual(client.entitlementRequestCount, 1)
        XCTAssertEqual(client.transactionStreamTerminationCount, 1)
    }

    func entitlementResult(productIds: Set<String>) -> StoreEntitlementResult {
        StoreEntitlementResult(
            verifiedProductIds: productIds,
            subscriptionEntitlements: [],
            subscriptionStatus: nil
        )
    }

    func makeManager(_ client: StoreClientFake) -> StoreManager {
        StoreManager(client: client, effects: .none)
    }

    func assertProductLoadingFailureStillGrantsAccess(
        productID: String,
        expectsLifetime: Bool
    ) async {
        let client = StoreClientFake()
        let productRetriesFinished = expectation(description: "All product retries finished")
        let entitlementResolved = expectation(description: "Entitlements resolved")
        client.productsHandler = { throw StoreProductLoadFailure.unavailable }
        client.onProductRequest = {
            if client.productRequestCount == 3 {
                productRetriesFinished.fulfill()
            }
        }
        client.entitlementResult = entitlementResult(productIds: [productID])
        client.onEntitlementRequest = { entitlementResolved.fulfill() }
        let manager = makeManager(client)

        manager.start()
        await fulfillment(of: [entitlementResolved, productRetriesFinished], timeout: 5)
        await Task.yield()

        XCTAssertEqual(manager.accessState, .pro)
        XCTAssertTrue(manager.isPro)
        XCTAssertEqual(manager.isLifetime, expectsLifetime)
        XCTAssertTrue(manager.products.isEmpty)
        XCTAssertEqual(client.productRequestCount, 3)
        XCTAssertEqual(client.entitlementRequestCount, 1)
        manager.stop()
    }
}

enum StoreProductLoadFailure: Error {
    case unavailable
}
