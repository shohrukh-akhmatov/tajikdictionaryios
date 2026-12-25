import Foundation
import XCTest
@testable import TajikDictionary

@MainActor
private final class ControlledEntitlementEnumeration {
    typealias Products = Set<PlusProductId>
    private(set) var starts = 0
    private var pending: [Int: CheckedContinuation<Products?, Never>] = [:]
    private var startWaiters: [Int: CheckedContinuation<Void, Never>] = [:]

    func load() async -> Products? {
        await withCheckedContinuation { continuation in
            starts += 1
            pending[starts] = continuation
            startWaiters.removeValue(forKey: starts)?.resume()
        }
    }

    func waitForStart(_ number: Int) async {
        guard starts < number else { return }
        await withCheckedContinuation { continuation in
            startWaiters[number] = continuation
        }
    }

    func complete(_ number: Int, with products: Products?) {
        guard let continuation = pending.removeValue(forKey: number) else {
            XCTFail("No enumeration to complete")
            return
        }
        continuation.resume(returning: products)
    }
}

final class StoreKitEntitlementRefreshTests: XCTestCase {
    @MainActor
    func testOlderPaidSnapshotCannotOverwriteNewerRevocationAndPendingRequestsCoalesce() async {
        let settings = NSObject()
        let owner = ObjectIdentifier(settings)
        let refresh = StoreKitEntitlementRefresh()
        let loader = ControlledEntitlementEnumeration()
        var applied: [Set<PlusProductId>] = []
        let apply: StoreKitEntitlementRefresh.Apply = { applied.append($0); return true }
        let first = refresh.submit(owner: owner, load: { await loader.load() }, apply: apply)
        await loader.waitForStart(1)
        let dropped = refresh.submit(owner: owner, load: { await loader.load() }, apply: apply)
        let latest = refresh.submit(owner: owner, load: { await loader.load() }, apply: apply)
        XCTAssertEqual(loader.starts, 1)
        XCTAssertFalse(refresh.isCurrent(owner: owner))
        loader.complete(1, with: [.monthly, .removeAds])
        await loader.waitForStart(2)
        XCTAssertTrue(applied.isEmpty)
        loader.complete(2, with: [])
        let firstConfirmed = await first()
        let droppedConfirmed = await dropped()
        let latestConfirmed = await latest()
        XCTAssertTrue(firstConfirmed)
        XCTAssertTrue(droppedConfirmed)
        XCTAssertTrue(latestConfirmed)
        XCTAssertEqual(applied, [[]])
        XCTAssertEqual(loader.starts, 2)
        XCTAssertTrue(refresh.isCurrent(owner: owner))
    }

    @MainActor
    func testReplacementSettingsNeverReceivesAnOlderStoreSnapshotOrConfirmation() async {
        let oldSettings = NSObject()
        let currentSettings = NSObject()
        let oldOwner = ObjectIdentifier(oldSettings)
        let currentOwner = ObjectIdentifier(currentSettings)
        let refresh = StoreKitEntitlementRefresh()
        let loader = ControlledEntitlementEnumeration()
        var oldStore: [Set<PlusProductId>] = []
        var currentStore: [Set<PlusProductId>] = []
        let old = refresh.submit(owner: oldOwner, load: { await loader.load() },
                                 apply: { oldStore.append($0); return true })
        await loader.waitForStart(1)
        let latest = refresh.submit(owner: currentOwner, load: { await loader.load() },
                                    apply: { currentStore.append($0); return true })
        loader.complete(1, with: [.proMonthly])
        await loader.waitForStart(2)
        loader.complete(2, with: [.adFreeMonthly])
        let oldConfirmed = await old()
        let latestConfirmed = await latest()
        XCTAssertFalse(oldConfirmed)
        XCTAssertTrue(latestConfirmed)
        XCTAssertTrue(oldStore.isEmpty)
        XCTAssertEqual(currentStore, [[.adFreeMonthly]])
        XCTAssertFalse(refresh.isCurrent(owner: oldOwner))
        XCTAssertTrue(refresh.isCurrent(owner: currentOwner))
    }

    @MainActor
    func testCanceledWaiterDoesNotCancelAccountRefreshAndFailureCanRecover() async {
        let settings = NSObject()
        let owner = ObjectIdentifier(settings)
        let refresh = StoreKitEntitlementRefresh()
        let loader = ControlledEntitlementEnumeration()
        var applied: [Set<PlusProductId>] = []
        let apply: StoreKitEntitlementRefresh.Apply = { applied.append($0); return true }
        let first = refresh.submit(owner: owner, load: { await loader.load() }, apply: apply)
        let waiter = Task { @MainActor in await first() }
        await loader.waitForStart(1)
        waiter.cancel()
        loader.complete(1, with: [.yearly])
        let canceledCallerConfirmedAccountRefresh = await waiter.value
        XCTAssertTrue(canceledCallerConfirmedAccountRefresh)
        XCTAssertEqual(applied, [[.yearly]])

        let failed = refresh.submit(owner: owner, load: { await loader.load() }, apply: apply)
        XCTAssertFalse(refresh.isCurrent(owner: owner))
        await loader.waitForStart(2)
        loader.complete(2, with: nil)
        let failureConfirmed = await failed()
        XCTAssertFalse(failureConfirmed)
        XCTAssertEqual(applied, [[.yearly]])
        XCTAssertFalse(refresh.isCurrent(owner: owner))

        let recovered = refresh.submit(owner: owner, load: { await loader.load() }, apply: apply)
        await loader.waitForStart(3)
        loader.complete(3, with: [])
        let freshConfirmed = await recovered()
        XCTAssertTrue(freshConfirmed)
        XCTAssertEqual(applied, [[.yearly], []])
    }
}
