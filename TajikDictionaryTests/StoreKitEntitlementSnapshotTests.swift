import XCTest
@testable import TajikDictionary

final class StoreKitEntitlementSnapshotTests: XCTestCase {
    func testVerifiedEmptyAndExcludedTransactionsAreAuthoritative() {
        var snapshot = StoreKitEntitlementSnapshot()
        XCTAssertEqual(snapshot.confirmedProducts, [])
        snapshot.observeVerified(productID: PlusProductId.monthly.rawValue, revoked: true, upgraded: false)
        snapshot.observeVerified(productID: PlusProductId.proMonthly.rawValue, revoked: false, upgraded: true)
        snapshot.observeVerified(productID: "unrecognized-product", revoked: false, upgraded: false)
        XCTAssertEqual(snapshot.confirmedProducts, [])
    }

    func testVerifiedActiveProductsRetainHistoricalEntitlements() {
        var snapshot = StoreKitEntitlementSnapshot()
        for product in [PlusProductId.monthly, .removeAds, .proYearly, .family] {
            snapshot.observeVerified(productID: product.rawValue, revoked: false, upgraded: false)
        }
        XCTAssertEqual(snapshot.confirmedProducts, [.monthly, .removeAds, .proYearly, .family])
    }

    func testUnverifiedResultNeverProducesAnEmptyOrPartialConfirmedSet() {
        var snapshot = StoreKitEntitlementSnapshot()
        snapshot.observeVerified(productID: PlusProductId.monthly.rawValue, revoked: false, upgraded: false)
        snapshot.observeUnverified()
        XCTAssertNil(snapshot.confirmedProducts)
        snapshot.observeVerified(productID: PlusProductId.proYearly.rawValue, revoked: false, upgraded: false)
        XCTAssertNil(snapshot.confirmedProducts)
        var unverifiedOnly = StoreKitEntitlementSnapshot()
        unverifiedOnly.observeUnverified()
        XCTAssertNil(unverifiedOnly.confirmedProducts)
    }

    @MainActor
    func testInconclusiveRefreshRetainsLastConfirmedStateWithoutSuccessThenVerifiedAbsenceCanDowngrade() async {
        let refresh = StoreKitEntitlementRefresh()
        let owner = NSObject()
        let id = ObjectIdentifier(owner)
        var confirmed: Set<PlusProductId> = [.monthly, .removeAds]
        let apply: StoreKitEntitlementRefresh.Apply = { products in
            confirmed = products
            return true
        }
        let initial = refresh.submit(owner: id, load: { [.monthly, .removeAds] }, apply: apply)
        let initialSuccess = await initial()
        XCTAssertTrue(initialSuccess)
        var snapshot = StoreKitEntitlementSnapshot()
        snapshot.observeVerified(productID: PlusProductId.yearly.rawValue, revoked: false, upgraded: false)
        snapshot.observeUnverified()
        let inconclusive = refresh.submit(owner: id, load: { snapshot.confirmedProducts }, apply: apply)
        let inconclusiveSuccess = await inconclusive()
        XCTAssertFalse(inconclusiveSuccess)
        XCTAssertFalse(refresh.isCurrent(owner: id))
        XCTAssertEqual(confirmed, [.monthly, .removeAds])

        let verifiedEmpty = refresh.submit(owner: id, load: { StoreKitEntitlementSnapshot().confirmedProducts }, apply: apply)
        let emptySuccess = await verifiedEmpty()
        XCTAssertTrue(emptySuccess)
        XCTAssertEqual(confirmed, [])
    }
}
