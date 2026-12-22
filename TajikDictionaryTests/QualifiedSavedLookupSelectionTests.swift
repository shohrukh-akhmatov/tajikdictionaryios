import Foundation
import XCTest
@testable import TajikDictionary

final class QualifiedSavedLookupSelectionTests: XCTestCase {
    private func operation(kind: QualifiedFavoriteOperationKind = .save,
                           language: String = "en", target: String = "tg") -> QualifiedFavoriteOperation {
        .init(operationId: "00000000-0000-4000-8000-000000000007",
              parentOperationId: kind == .delete ? "00000000-0000-4000-8000-000000000006" : nil,
              kind: kind,
              identity: .init(packageSha256: String(repeating: "a", count: 64), entryId: 42,
                              rowFingerprint: String(repeating: "b", count: 64)),
              snapshot: .init(lang: language, headword: "café", preview: "café",
                              previewTarget: target, addedAtMs: 12),
              occurredAtMs: 15)
    }

    private func proof(_ op: QualifiedFavoriteOperation, package: String? = nil,
                       entryID: Int64? = nil, fingerprint: String? = nil,
                       lang: String? = nil, spelling: String? = nil, preview: String? = nil,
                       target: String? = nil, mode: DictionaryMode = .tjEn) -> QualifiedFavoriteSnapshotProof {
        .init(identity: .init(packageSha256: package ?? op.identity.packageSha256,
                              entryID: entryID ?? op.identity.entryId,
                              rowFingerprint: fingerprint ?? op.identity.rowFingerprint),
              lang: lang ?? op.snapshot.lang, headword: spelling ?? op.snapshot.headword,
              preview: preview ?? op.snapshot.preview, previewTarget: target ?? op.snapshot.previewTarget, mode: mode)
    }

    func testLegacyRequestContainsSpellingLanguageAndOnlySupportedPairs() {
        let selection = QualifiedSavedLookupSelection.legacy(lang: "uz", headword: "old spelling")
        XCTAssertEqual(selection.lang, .uzbek)
        XCTAssertEqual(selection.spelling, "old spelling")
        XCTAssertEqual(Set(selection.availableModes), Set([.uzRu, .uzEn]))
        XCTAssertTrue(QualifiedSavedLookupSelection.legacy(lang: "unknown", headword: "old").availableModes.isEmpty)
        XCTAssertTrue(QualifiedSavedLookupSelection.legacy(lang: "en", headword: "  ").availableModes.isEmpty)
        XCTAssertFalse(selection.confirms(proof(operation()), mode: .tjEn))
    }

    func testQualifiedCurrentProofChecksPackageFingerprintDirectionAndRawDisplayBytes() {
        let op = operation()
        let selection = QualifiedSavedLookupSelection.qualified(op)
        XCTAssertEqual(selection.availableModes, [.tjEn])
        XCTAssertTrue(selection.confirms(proof(op), mode: .tjEn))
        XCTAssertFalse(selection.confirms(nil, mode: .tjEn))
        XCTAssertFalse(selection.confirms(proof(op, package: String(repeating: "c", count: 64)), mode: .tjEn))
        XCTAssertFalse(selection.confirms(proof(op, entryID: 43), mode: .tjEn))
        XCTAssertFalse(selection.confirms(proof(op, fingerprint: String(repeating: "d", count: 64)), mode: .tjEn))
        XCTAssertFalse(selection.confirms(proof(op, lang: "ru"), mode: .tjEn))
        let equivalent = "cafe\u{0301}"
        XCTAssertEqual(equivalent, op.snapshot.headword)
        XCTAssertFalse(selection.confirms(proof(op, spelling: equivalent), mode: .tjEn))
        XCTAssertFalse(selection.confirms(proof(op, preview: equivalent), mode: .tjEn))
        XCTAssertFalse(selection.confirms(proof(op, target: "ru"), mode: .tjEn))
        XCTAssertFalse(selection.confirms(proof(op, mode: .ruEn), mode: .tjEn))
        XCTAssertFalse(selection.confirms(proof(op), mode: .ruEn))
        let deleted = operation(kind: .delete)
        XCTAssertTrue(QualifiedSavedLookupSelection.qualified(deleted).availableModes.isEmpty)
        XCTAssertFalse(QualifiedSavedLookupSelection.qualified(deleted).confirms(proof(deleted), mode: .tjEn))
    }

    func testMountedVisitCannotRemintAfterDepartureOrAcceptAnotherVisitToken() throws {
        let original = QualifiedSavedMountedVisit()
        let first = try XCTUnwrap(original.begin())
        XCTAssertTrue(original.allows(first))
        XCTAssertNil(original.begin())
        XCTAssertTrue(original.allows(first))
        XCTAssertFalse(original.allows(UUID()))
        // A presented child retains the same live parent lease, not a
        // copied permission that survives parent disappearance.
        let retainedBySheet = original
        original.retire()
        XCTAssertFalse(retainedBySheet.allows(first))
        XCTAssertFalse(original.allows(first))
        XCTAssertNil(original.begin())
        XCTAssertNil(original.token)

        let fresh = QualifiedSavedMountedVisit()
        let next = try XCTUnwrap(fresh.begin())
        XCTAssertNotEqual(first, next)
        XCTAssertFalse(fresh.allows(first))
        XCTAssertTrue(fresh.allows(next))
        fresh.retire()
        XCTAssertFalse(fresh.allows(next))
    }

    func testAdmissionBindsScopeAndModeEpochNotOnlyNumericProfileID() {
        let object = NSObject()
        let owner = QualifiedFavoriteMountedStoreOrigin(settingsID: ObjectIdentifier(object),
            profileIDBytes: Data("learner".utf8), profileCreatedAtMs: 42, role: "adult", activation: UUID(),
            contextID: ObjectIdentifier(object), containerID: ObjectIdentifier(object), dictionaryMode: .tjEn)
        let frame = QualifiedFavoriteStoreReadFrame(owner: owner, dictionaryModeActivation: UUID())
        let scope = QualifiedFavoriteStoreScope(profileIDBytes: owner.profileIDBytes,
            profileCreatedAtMs: owner.profileCreatedAtMs, incarnation: "00000000-0000-4000-8000-000000000001")
        let admission = QualifiedSavedPresentationAdmission(frame: frame, scope: scope)
        XCTAssertEqual(admission, .init(frame: frame, scope: scope))
        XCTAssertNotEqual(admission, .init(frame: .init(owner: owner, dictionaryModeActivation: UUID()), scope: scope))
        XCTAssertNotEqual(admission, .init(frame: frame, scope: .init(profileIDBytes: scope.profileIDBytes,
            profileCreatedAtMs: scope.profileCreatedAtMs, incarnation: "00000000-0000-4000-8000-000000000002")))
    }
}
