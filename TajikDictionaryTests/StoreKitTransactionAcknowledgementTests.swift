import Foundation
import XCTest
@testable import TajikDictionary

final class StoreKitTransactionAcknowledgementTests: XCTestCase {
    func testNoConclusiveReconciliationNeverAcknowledgesEvenTerminalReceipt() {
        for revoked in [false, true] {
            for upgraded in [false, true] {
                XCTAssertEqual(StoreKitTransactionAcknowledgement.decide(
                    product: .monthly, revoked: revoked, upgraded: upgraded, expired: true,
                    confirmedProducts: nil, unlocked: true), .held)
            }
        }
    }

    func testPaidReceiptRequiresExactProductAndActualAccess() {
        XCTAssertEqual(StoreKitTransactionAcknowledgement.decide(
            product: .monthly, revoked: false, upgraded: false, expired: false,
            confirmedProducts: [.yearly], unlocked: true), .held)
        XCTAssertEqual(StoreKitTransactionAcknowledgement.decide(
            product: .monthly, revoked: false, upgraded: false, expired: false,
            confirmedProducts: [.monthly], unlocked: false), .held)
        XCTAssertEqual(StoreKitTransactionAcknowledgement.decide(
            product: .monthly, revoked: false, upgraded: false, expired: false,
            confirmedProducts: [.monthly], unlocked: true), .delivered)
        XCTAssertEqual(StoreKitTransactionAcknowledgement.decide(
            product: nil, revoked: false, upgraded: false, expired: true,
            confirmedProducts: [], unlocked: false), .held)
    }

    func testTerminalReceiptsRequireReconciliationAndNeverClaimDelivery() {
        XCTAssertEqual(StoreKitTransactionAcknowledgement.decide(
            product: .monthly, revoked: true, upgraded: false, expired: false,
            confirmedProducts: [.monthly], unlocked: true), .terminal)
        XCTAssertEqual(StoreKitTransactionAcknowledgement.decide(
            product: .monthly, revoked: false, upgraded: true, expired: false,
            confirmedProducts: [.yearly], unlocked: true), .terminal)
        XCTAssertEqual(StoreKitTransactionAcknowledgement.decide(
            product: .monthly, revoked: false, upgraded: false, expired: true,
            confirmedProducts: [], unlocked: false), .terminal)
        XCTAssertEqual(StoreKitTransactionAcknowledgement.decide(
            product: .monthly, revoked: false, upgraded: false, expired: false,
            confirmedProducts: [], unlocked: false), .held)
    }

    func testConcurrentFinishingReportsFreshDeliveryWithoutSecondFinish() {
        var inFlight: Set<UInt64> = []
        let listener = StoreKitTransactionAcknowledgement.beginFinish(.delivered, transactionID: 42, inFlight: &inFlight)
        XCTAssertEqual(listener.result, .delivered)
        XCTAssertTrue(listener.shouldFinish)
        let purchase = StoreKitTransactionAcknowledgement.beginFinish(.delivered, transactionID: 42, inFlight: &inFlight)
        XCTAssertEqual(purchase.result, .delivered)
        XCTAssertFalse(purchase.shouldFinish)
        let inconclusive = StoreKitTransactionAcknowledgement.beginFinish(.held, transactionID: 42, inFlight: &inFlight)
        XCTAssertEqual(inconclusive.result, .held)
        XCTAssertFalse(inconclusive.shouldFinish)
        XCTAssertEqual(inFlight, [42])
        inFlight.remove(42)
        XCTAssertTrue(StoreKitTransactionAcknowledgement.beginFinish(.terminal, transactionID: 42, inFlight: &inFlight).shouldFinish)
    }

    func testExpiryRequiresVerifiedSigningTimeRatherThanDeviceClock() {
        let signed = Date(timeIntervalSince1970: 100)
        XCTAssertFalse(StoreKitTransactionAcknowledgement.expiryEstablished(expirationDate: nil, signedDate: signed))
        XCTAssertFalse(StoreKitTransactionAcknowledgement.expiryEstablished(expirationDate: Date(timeIntervalSince1970: 101), signedDate: signed))
        XCTAssertTrue(StoreKitTransactionAcknowledgement.expiryEstablished(expirationDate: signed, signedDate: signed))
        XCTAssertTrue(StoreKitTransactionAcknowledgement.expiryEstablished(expirationDate: Date(timeIntervalSince1970: 99), signedDate: signed))
    }

    func testGracePeriodStillRequiresActualAccessAndDoesNotDowngradeByClock() {
        XCTAssertEqual(StoreKitTransactionAcknowledgement.decide(
            product: .monthly, revoked: false, upgraded: false, expired: true,
            confirmedProducts: [.monthly], unlocked: false), .held)
        XCTAssertEqual(StoreKitTransactionAcknowledgement.decide(
            product: .monthly, revoked: false, upgraded: false, expired: true,
            confirmedProducts: [.monthly], unlocked: true), .delivered)
    }
}
