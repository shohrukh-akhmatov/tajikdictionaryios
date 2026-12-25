import XCTest
@testable import TajikDictionary

final class LaunchPlanTests: XCTestCase {
    private struct Catalog: Decodable {
        struct Group: Decodable { let subscriptions: [Item] }
        struct Item: Decodable {
            let productID: String
            let recurringSubscriptionPeriod: String
            let displayPrice: String
            let groupNumber: Int
        }
        let subscriptionGroups: [Group]
    }

    func testLaunchCatalogPricesPeriodsAndUpgradeOrder() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Jahon", withExtension: "storekit"))
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
        XCTAssertEqual(catalog.subscriptionGroups.count, 1)
        let products = try XCTUnwrap(catalog.subscriptionGroups.first?.subscriptions)
        let expected: [PlusProductId: String] = [
            .adFreeMonthly: "0.99", .adFreeYearly: "9.99",
            .monthly: "2.99", .yearly: "29.99",
            .proMonthly: "3.99", .proYearly: "39.99",
        ]
        XCTAssertEqual(Set(products.map(\.productID)), Set(expected.keys.map(\.rawValue)))
        for product in products {
            let id = try XCTUnwrap(PlusProductId(rawValue: product.productID))
            XCTAssertEqual(product.displayPrice, expected[id])
            XCTAssertEqual(product.recurringSubscriptionPeriod, product.productID.hasSuffix("_yearly") ? "P1Y" : "P1M")
            XCTAssertEqual(product.groupNumber, id.plan == .pro ? 1 : id.plan == .plus ? 2 : 3)
        }
    }

    @MainActor
    func testActivePlusOnlyOfferPolicyAndDisabledFallback() {
        XCTAssertTrue(StudyPlanOfferPolicy.offersEnabled)
        XCTAssertEqual(StudyPlanOfferPolicy.offeredProducts(), [.monthly, .yearly])
        XCTAssertTrue(StudyPlanOfferPolicy.offeredProducts(enabled: false).isEmpty)
        XCTAssertEqual(
            StudyPlanOfferPolicy.offeredProducts(enabled: true, adsEnabled: true),
            [.monthly, .yearly, .adFreeMonthly, .adFreeYearly]
        )
        XCTAssertTrue(StudyPlanOfferPolicy.offeredProducts(enabled: false, adsEnabled: true).isEmpty)
        for product in PlusProductId.allCases {
            let isPlus = product == .monthly || product == .yearly
            let isPlusOrAdFree = isPlus || product == .adFreeMonthly || product == .adFreeYearly
            XCTAssertEqual(StudyPlanOfferPolicy.permitsNewPurchase(product), isPlus)
            XCTAssertEqual(StudyPlanOfferPolicy.permitsNewPurchase(product, adsEnabled: true), isPlusOrAdFree)
            XCTAssertEqual(StoreKitManager.shared.canPurchase(product, in: .free, adsRemoved: false), isPlus)
            XCTAssertFalse(StudyPlanOfferPolicy.permitsNewPurchase(product, enabled: false))
            XCTAssertFalse(StudyPlanOfferPolicy.permitsNewPurchase(product, enabled: false, adsEnabled: true))
        }
        XCTAssertEqual(PlusProductId(rawValue: "jahon_pro_monthly")?.plan, .pro)
        XCTAssertEqual(PlusProductId(rawValue: "zabonomuz_plus_family")?.plan, .pro)
        XCTAssertEqual(PlusProductId(rawValue: "zabonomuz_plus_monthly")?.plan, .plus)
        XCTAssertEqual(PlusProductId(rawValue: "jahon_adfree_yearly")?.plan, .adFree)
    }

    @MainActor
    func testUpgradeExpirationAndLegacyEntitlements() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let store = StoreKitManager.shared
        store.apply([.adFreeYearly], settings: settings)
        XCTAssertTrue(settings.adsRemovedEffective)
        XCTAssertFalse(settings.plusActive)
        store.apply([.adFreeYearly, .monthly], settings: settings)
        XCTAssertEqual(settings.studyPlan, .plus)
        store.apply([.proMonthly, .yearly], settings: settings)
        XCTAssertEqual(settings.studyPlan, .pro)
        store.apply([.removeAds], settings: settings)
        XCTAssertEqual(settings.studyPlan, .free)
        XCTAssertTrue(settings.adsRemovedEffective)
        store.apply([], settings: settings)
        XCTAssertFalse(settings.adsRemovedEffective)
    }
}
