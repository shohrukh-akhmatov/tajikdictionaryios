import Foundation
import XCTest
@testable import TajikDictionary

final class RecentHistoryRouteReceiptTests: XCTestCase {
    private let retained = (0..<5).map { _ in NSObject() }
    private let activation = UUID(), dictionaryEpoch = UUID()

    private func owner(profile: String = "learner", epoch: UUID? = nil,
                       createdAt: Int64 = 1, context: Int = 1) -> WordGameMountedOwner {
        .init(settingsID: ObjectIdentifier(retained[0]), profileID: profile, createdAtMs: createdAt,
              kind: .adult, activation: epoch ?? activation,
              contextID: ObjectIdentifier(retained[context]), containerID: ObjectIdentifier(retained[2]))
    }

    private func scope(owner: WordGameMountedOwner? = nil, repository: Int = 3,
                       modeEpoch: UUID? = nil) -> RecentHistoryRouteScope {
        .init(owner: owner ?? self.owner(), repositoryID: ObjectIdentifier(retained[repository]),
              dictionaryModeActivation: modeEpoch ?? dictionaryEpoch)
    }

    func testOnlyCurrentMountedGenericHistoryRouteCanBeOpened() {
        let expected = RecentHistoryRouteReceipt(scope: scope())
        XCTAssertTrue(expected.matches(currentScope: expected.scope, activeReceipt: expected))
        for changed in [
            nil, scope(owner: owner(profile: "other")), scope(owner: owner(epoch: UUID())),
            scope(owner: owner(createdAt: 2)), scope(owner: owner(context: 4)),
            scope(repository: 4), scope(modeEpoch: UUID())
        ] as [RecentHistoryRouteScope?] {
            XCTAssertFalse(expected.matches(currentScope: changed, activeReceipt: expected))
        }
        XCTAssertFalse(expected.matches(currentScope: expected.scope, activeReceipt: nil))
        let fresh = RecentHistoryRouteReceipt(scope: expected.scope)
        XCTAssertFalse(expected.matches(currentScope: expected.scope, activeReceipt: fresh))
        XCTAssertTrue(fresh.matches(currentScope: expected.scope, activeReceipt: fresh))
    }
}
