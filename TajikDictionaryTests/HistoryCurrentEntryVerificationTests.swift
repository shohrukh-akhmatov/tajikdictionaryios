import Foundation
import XCTest
@testable import TajikDictionary

final class HistoryCurrentEntryVerificationTests: XCTestCase {
    private let retained = (0..<5).map { _ in NSObject() }
    private let activation = UUID(), modeEpoch = UUID()

    private func assertion(id: Int64 = 7, lang: String = "tg", headword: String = "об", preview: String = "water")
        -> HistoryCurrentEntryAssertion {
        .init(entryID: id, lang: Array(lang.utf8), headword: Array(headword.utf8), preview: Array(preview.utf8))
    }

    private func proof(id: Int64 = 7, lang: String = "tg", headword: String = "об", preview: String = "water",
                       mode: DictionaryMode = .tjEn, target: String = "en") -> QualifiedFavoriteSnapshotProof {
        .init(identity: .init(packageSha256: String(repeating: "a", count: 64), entryID: id,
                              rowFingerprint: String(repeating: "b", count: 64)),
              lang: lang, headword: headword, preview: preview, previewTarget: target, mode: mode)
    }

    func testOnlyMatchingCurrentPackageDisplayFieldsMayOpen() {
        let old = assertion()
        XCTAssertTrue(old.matchesCurrent(proof(), mode: .tjEn))
        XCTAssertFalse(old.matchesCurrent(nil, mode: .tjEn))
        XCTAssertFalse(old.matchesCurrent(proof(id: 8), mode: .tjEn))
        XCTAssertFalse(old.matchesCurrent(proof(lang: "en"), mode: .tjEn))
        XCTAssertFalse(old.matchesCurrent(proof(headword: "дигар"), mode: .tjEn))
        XCTAssertFalse(old.matchesCurrent(proof(preview: "changed sense"), mode: .tjEn))
        XCTAssertFalse(old.matchesCurrent(proof(mode: .tjRu, target: "ru"), mode: .tjEn))
        XCTAssertFalse(old.matchesCurrent(proof(target: "ru"), mode: .tjEn))
        XCTAssertNil(assertion(preview: "").fields(mode: .tjEn))
        XCTAssertNil(assertion(lang: "ru").fields(mode: .tjEn))
        XCTAssertFalse(assertion(headword: "é").matchesCurrent(proof(headword: "e\u{301}"), mode: .tjEn))
    }

    private func owner(profile: String = "learner", epoch: UUID? = nil, context: Int = 1) -> WordGameMountedOwner {
        .init(settingsID: ObjectIdentifier(retained[0]), profileID: profile, createdAtMs: 1, kind: .adult,
              activation: epoch ?? activation, contextID: ObjectIdentifier(retained[context]),
              containerID: ObjectIdentifier(retained[2]))
    }

    func testDestinationCannotBorrowAnotherMountedOwnerRepositoryOrModeVisit() {
        let current = owner(), repositoryID = ObjectIdentifier(retained[3])
        let destination = HistoryVerifiedDestination(id: UUID(), entryID: 7, owner: current,
            repositoryID: repositoryID, mode: .tjEn, modeActivation: modeEpoch)
        XCTAssertTrue(destination.matches(owner: current, repositoryID: repositoryID, mode: .tjEn, activation: modeEpoch))
        XCTAssertFalse(destination.matches(owner: nil, repositoryID: repositoryID, mode: .tjEn, activation: modeEpoch))
        XCTAssertFalse(destination.matches(owner: owner(profile: "other"), repositoryID: repositoryID, mode: .tjEn, activation: modeEpoch))
        XCTAssertFalse(destination.matches(owner: owner(epoch: UUID()), repositoryID: repositoryID, mode: .tjEn, activation: modeEpoch))
        XCTAssertFalse(destination.matches(owner: owner(context: 4), repositoryID: repositoryID, mode: .tjEn, activation: modeEpoch))
        XCTAssertFalse(destination.matches(owner: current, repositoryID: ObjectIdentifier(retained[4]), mode: .tjEn, activation: modeEpoch))
        XCTAssertFalse(destination.matches(owner: current, repositoryID: repositoryID, mode: .tjRu, activation: modeEpoch))
        XCTAssertFalse(destination.matches(owner: current, repositoryID: repositoryID, mode: .tjEn, activation: UUID()))
    }
}
