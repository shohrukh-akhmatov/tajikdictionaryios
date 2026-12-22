import Foundation
import XCTest
@testable import TajikDictionary

final class QualifiedFavoriteOperationCodecTests: XCTestCase {
    // Exact shared Android/iOS compact synthetic bytes; no final newline.
    private let fixture = #"{"format":"jahon-qualified-favorite-operations","version":3,"qualifiedFavoriteVersion":2,"learnerIncarnation":"00000000-0000-4000-8000-000000000001","operations":[{"operationId":"00000000-0000-4000-8000-000000000002","parentOperationId":null,"kind":"save","identity":{"packageSha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","entryId":"42","rowFingerprint":"36a0013ffe72a6daf0da775b257c8e690ae545eedd1287af7fbf9e7fbf7487ae"},"snapshot":{"lang":"tg","headword":"китоб","preview":"book","previewTarget":"en","addedAtMs":"1700000000000"},"occurredAtMs":"1700000000100"},{"operationId":"00000000-0000-4000-8000-000000000003","parentOperationId":"00000000-0000-4000-8000-000000000002","kind":"delete","identity":{"packageSha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","entryId":"42","rowFingerprint":"36a0013ffe72a6daf0da775b257c8e690ae545eedd1287af7fbf9e7fbf7487ae"},"snapshot":{"lang":"tg","headword":"китоб","preview":"book","previewTarget":"en","addedAtMs":"1700000000000"},"occurredAtMs":"1690000000000"}],"legacyUnresolved":[]}"#
    private let learner = "00000000-0000-4000-8000-000000000001"
    private let saveID = "00000000-0000-4000-8000-000000000002"
    private let deleteID = "00000000-0000-4000-8000-000000000003"
    private let otherID = "00000000-0000-4000-8000-000000000004"
    private let otherLearner = "00000000-0000-4000-8000-000000000005"

    private func decoded() throws -> QualifiedFavoriteOperationEnvelope {
        try XCTUnwrap(QualifiedFavoriteOperationCodec.decode(Data(fixture.utf8)))
    }

    private func envelope(_ rows: [QualifiedFavoriteOperation], owner: String? = nil,
                          legacy: [String] = []) -> QualifiedFavoriteOperationEnvelope {
        .init(learnerIncarnation: owner ?? learner, operations: rows, legacyUnresolved: legacy)
    }

    private func row(_ original: QualifiedFavoriteOperation, id: String? = nil, parent: String?,
                     kind: QualifiedFavoriteOperationKind? = nil,
                     identity: QualifiedFavoriteOperationIdentity? = nil,
                     snapshot: QualifiedFavoriteOperationSnapshot? = nil) -> QualifiedFavoriteOperation {
        .init(operationId: id ?? original.operationId, parentOperationId: parent,
              kind: kind ?? original.kind, identity: identity ?? original.identity,
              snapshot: snapshot ?? original.snapshot, occurredAtMs: original.occurredAtMs)
    }

    private func plan(_ local: QualifiedFavoriteOperationEnvelope, _ incoming: QualifiedFavoriteOperationEnvelope,
                      identity: QualifiedFavoriteOperationIdentity,
                      evidence: QualifiedFavoriteLocalEvidence) -> QualifiedFavoriteMergeResult {
        QualifiedFavoriteMergePlanner.plan(local: local, incoming: incoming, expectedLearner: learner,
                                           currentIdentity: identity, evidence: evidence)
    }

    func testSharedExactWireAndOldDecodersCannotSilentlyDowngrade() throws {
        let data = Data(fixture.utf8)
        let current = try decoded()
        XCTAssertEqual(current.learnerIncarnation, learner)
        XCTAssertEqual(current.operations.map(\.operationId), [saveID, deleteID])
        XCTAssertEqual(QualifiedFavoriteOperationCodec.encode(current), data)
        // Actual old codec doesn't check version alone. The distinct root
        // cannot satisfy either legacy dictionary shape or raw record array.
        XCTAssertThrowsError(try FavoritesBackup.decodeFull(from: data))
        XCTAssertThrowsError(try FavoritesBackup.decodeProfiles(from: data))
        let old = Data(#"{"version":1,"exportedAt":0,"favorites":[]}"#.utf8)
        XCTAssertTrue(try FavoritesBackup.decodeFull(from: old).favorites.isEmpty)
        XCTAssertNil(QualifiedFavoriteOperationCodec.decode(old))
    }

    func testStrictMalformedDuplicateKeyAndBoundsReject() throws {
        for invalid in [
            fixture + " {}",
            fixture.replacingOccurrences(of: #""version":3"#, with: #""version":3,"version":3"#),
            fixture.replacingOccurrences(of: #""version":3"#, with: #""version":3,"ver\u0073ion":3"#),
            fixture.replacingOccurrences(of: #""version":3"#, with: #""version":2"#),
            fixture.replacingOccurrences(of: #""qualifiedFavoriteVersion":2"#, with: #""qualifiedFavoriteVersion":2.0"#),
            fixture.replacingOccurrences(of: #""legacyUnresolved":[]}"#, with: #""legacyUnresolved":[],"extra":null}"#),
            fixture.replacingOccurrences(of: #""entryId":"42""#, with: #""entryId":"042""#),
            fixture.replacingOccurrences(of: #""entryId":"42""#, with: #""entryId":42"#),
            fixture.replacingOccurrences(of: #""entryId":"42""#, with: #""entryId":"9007199254740992""#),
            fixture.replacingOccurrences(of: #""entryId":"42""#, with: #""entryId":"0""#),
            fixture.replacingOccurrences(of: String(repeating: "a", count: 64), with: String(repeating: "A", count: 64)),
            fixture.replacingOccurrences(of: #""lang":"tg""#, with: #""lang":"xx""#),
            fixture.replacingOccurrences(of: #""previewTarget":"en""#, with: #""previewTarget":"tg""#),
            fixture.replacingOccurrences(of: #""occurredAtMs":"1690000000000""#, with: #""occurredAtMs":"-1""#),
            fixture.replacingOccurrences(of: #""preview":"book""#, with: #""preview":"\uD800""#),
            fixture.replacingOccurrences(of: #""preview":"book""#, with: #""preview":"\u0000""#),
            fixture.replacingOccurrences(of: #""legacyUnresolved":[]"#, with: #""legacyUnresolved":[""]"#),
            fixture.replacingOccurrences(of: #""legacyUnresolved":[]"#, with: #""legacyUnresolved":[null]"#),
            fixture.replacingOccurrences(of: #""parentOperationId":null"#, with: #""parentOperationId":false"#),
            fixture.replacingOccurrences(of: #""kind":"save""#, with: #""kind":"delete""#),
        ] {
            XCTAssertNil(QualifiedFavoriteOperationCodec.decode(Data(invalid.utf8)), invalid)
        }
        var invalidUTF8 = Data(fixture.utf8)
        let offset = try XCTUnwrap(invalidUTF8.firstIndex(of: 0xD0))
        invalidUTF8[offset] = 0xFF
        XCTAssertNil(QualifiedFavoriteOperationCodec.decode(invalidUTF8))
        XCTAssertNil(QualifiedFavoriteOperationCodec.decode(Data(repeating: 32, count: 5_000_001)))
        let source = try decoded()
        XCTAssertNil(QualifiedFavoriteOperationCodec.encode(envelope(source.operations, legacy: [String(repeating: "x", count: 65_537)])))
        XCTAssertNil(QualifiedFavoriteOperationCodec.encode(envelope(source.operations, legacy: Array(repeating: "x", count: 1_025))))
    }

    func testCanonicalControlEscapesAndExplicitUnicodeWhitespacePolicy() throws {
        let control = #"{"format":"jahon-qualified-favorite-operations","version":3,"qualifiedFavoriteVersion":2,"learnerIncarnation":"00000000-0000-4000-8000-000000000001","operations":[{"operationId":"00000000-0000-4000-8000-000000000002","parentOperationId":null,"kind":"save","identity":{"packageSha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","entryId":"42","rowFingerprint":"36a0013ffe72a6daf0da775b257c8e690ae545eedd1287af7fbf9e7fbf7487ae"},"snapshot":{"lang":"tg","headword":"китоб","preview":"b\u0008\u0009\u000a\u000b\u000c\u000d\u001fook","previewTarget":"en","addedAtMs":"1700000000000"},"occurredAtMs":"1700000000100"},{"operationId":"00000000-0000-4000-8000-000000000003","parentOperationId":"00000000-0000-4000-8000-000000000002","kind":"delete","identity":{"packageSha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","entryId":"42","rowFingerprint":"36a0013ffe72a6daf0da775b257c8e690ae545eedd1287af7fbf9e7fbf7487ae"},"snapshot":{"lang":"tg","headword":"китоб","preview":"b\u0008\u0009\u000a\u000b\u000c\u000d\u001fook","previewTarget":"en","addedAtMs":"1700000000000"},"occurredAtMs":"1690000000000"}],"legacyUnresolved":["raw\u0009\u000a\u000d\u001f"]}"#
        let decoded = try XCTUnwrap(QualifiedFavoriteOperationCodec.decode(Data(control.utf8)))
        XCTAssertEqual(QualifiedFavoriteOperationCodec.encode(decoded), Data(control.utf8))
        for op in decoded.operations {
            XCTAssertEqual(Array(op.snapshot.preview.utf8), [98, 8, 9, 10, 11, 12, 13, 31, 111, 111, 107])
        }
        XCTAssertEqual(Array(decoded.legacyUnresolved[0].utf8), [114, 97, 119, 9, 10, 13, 31])
        let whitespaceCodepoints: [UInt32] = [
            0x0009, 0x000A, 0x000B, 0x000C, 0x000D, 0x0020, 0x0085, 0x00A0, 0x1680,
            0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200A,
            0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
        ]
        let original = try self.decoded().operations[0]
        for point in whitespaceCodepoints {
            let blank = String(try XCTUnwrap(UnicodeScalar(point)))
            let badHeadword = QualifiedFavoriteOperationSnapshot(lang: original.snapshot.lang, headword: blank,
                preview: original.snapshot.preview, previewTarget: original.snapshot.previewTarget,
                addedAtMs: original.snapshot.addedAtMs)
            let badPreview = QualifiedFavoriteOperationSnapshot(lang: original.snapshot.lang, headword: original.snapshot.headword,
                preview: blank, previewTarget: original.snapshot.previewTarget, addedAtMs: original.snapshot.addedAtMs)
            XCTAssertNil(QualifiedFavoriteOperationCodec.encode(envelope([row(original, parent: nil, snapshot: badHeadword)])))
            XCTAssertNil(QualifiedFavoriteOperationCodec.encode(envelope([row(original, parent: nil, snapshot: badPreview)])))
        }
        let nbspace = fixture.replacingOccurrences(of: #""preview":"book""#, with: #""preview":"\u00a0""#)
        XCTAssertNil(QualifiedFavoriteOperationCodec.decode(Data(nbspace.utf8)))
        let mixed = fixture.replacingOccurrences(of: #""preview":"book""#, with: #""preview":"\u00a0book\u00a0""#)
        let accepted = try XCTUnwrap(QualifiedFavoriteOperationCodec.decode(Data(mixed.utf8)))
        XCTAssertEqual(Array(accepted.operations[0].snapshot.preview.utf8), [194, 160, 98, 111, 111, 107, 194, 160])
        // Opaque legacy whitespace is not an interpreted or deletable row.
        XCTAssertNotNil(QualifiedFavoriteOperationCodec.encode(envelope([], legacy: ["\u{00A0}"])))
    }

    func testReplayAncestorAndCompleteDescendantIgnoreWallClock() throws {
        let wire = try decoded(), save = wire.operations[0], delete = wire.operations[1]
        let empty = envelope([])
        let localSave = envelope([save])
        XCTAssertLessThan(delete.occurredAtMs, save.occurredAtMs)
        XCTAssertEqual(plan(empty, wire, identity: save.identity, evidence: .provenEmpty), .proposeDescendant([save, delete]))
        XCTAssertEqual(plan(localSave, wire, identity: save.identity,
                            evidence: .knownTip(operationId: saveID, liveSnapshot: save.snapshot)), .proposeDescendant([save, delete]))
        let deleted: QualifiedFavoriteLocalEvidence = .knownTip(operationId: deleteID, liveSnapshot: nil)
        XCTAssertEqual(plan(wire, wire, identity: save.identity, evidence: deleted), .noChange)
        XCTAssertEqual(plan(wire, localSave, identity: save.identity, evidence: deleted), .noChange)
        XCTAssertEqual(plan(localSave, envelope([delete]), identity: save.identity,
                            evidence: .knownTip(operationId: saveID, liveSnapshot: save.snapshot)), .proposeDescendant([save, delete]))
        XCTAssertEqual(plan(empty, envelope([delete]), identity: save.identity, evidence: .provenEmpty), .unresolved(.missingParent))
        XCTAssertEqual(plan(localSave, wire, identity: save.identity, evidence: .provenEmpty), .unresolved(.localEvidence))
        XCTAssertEqual(plan(wire, wire, identity: save.identity,
                            evidence: .knownTip(operationId: deleteID, liveSnapshot: save.snapshot)), .unresolved(.localEvidence))
    }

    func testNeverMergeWrongOwnerLegacyReusedIDOrDivergence() throws {
        let wire = try decoded(), save = wire.operations[0], delete = wire.operations[1]
        let empty = envelope([]), local = envelope([save])
        let evidence: QualifiedFavoriteLocalEvidence = .knownTip(operationId: saveID, liveSnapshot: save.snapshot)
        XCTAssertEqual(plan(local, envelope(wire.operations, owner: otherLearner), identity: save.identity, evidence: evidence), .unresolved(.wrongLearner))
        let opaque = ["{\"deletedFavoriteIds\":[42]}", " ", "{}"]
        let legacy = envelope(wire.operations, legacy: opaque + opaque)
        XCTAssertEqual(QualifiedFavoriteOperationCodec.decode(try XCTUnwrap(QualifiedFavoriteOperationCodec.encode(legacy)))?.legacyUnresolved, opaque + opaque)
        XCTAssertEqual(plan(local, legacy, identity: save.identity, evidence: evidence), .unresolved(.legacyUnresolved))
        let reused = QualifiedFavoriteOperationIdentity(packageSha256: String(repeating: "b", count: 64),
                                                         entryId: save.identity.entryId, rowFingerprint: save.identity.rowFingerprint)
        XCTAssertEqual(plan(empty, envelope([row(save, parent: nil, identity: reused)]), identity: save.identity, evidence: .provenEmpty), .unresolved(.differentIdentity))
        let sibling = row(delete, id: otherID, parent: saveID)
        XCTAssertEqual(plan(wire, envelope([save, sibling]), identity: save.identity,
                            evidence: .knownTip(operationId: deleteID, liveSnapshot: nil)), .unresolved(.divergent))
        XCTAssertEqual(plan(local, envelope([row(save, id: otherID, parent: nil)]), identity: save.identity, evidence: evidence), .unresolved(.divergent))
        XCTAssertEqual(plan(local, wire, identity: save.identity, evidence: .unresolved), .unresolved(.localEvidence))
    }

    func testByteExactSnapshotsCollisionsCyclesAndKnownParentValidation() throws {
        let wire = try decoded(), save = wire.operations[0], delete = wire.operations[1]
        let composed = QualifiedFavoriteOperationSnapshot(lang: "tg", headword: "caf\u{00E9}", preview: "book",
                                                           previewTarget: "en", addedAtMs: save.snapshot.addedAtMs)
        let decomposed = QualifiedFavoriteOperationSnapshot(lang: "tg", headword: "cafe\u{0301}", preview: "book",
                                                             previewTarget: "en", addedAtMs: save.snapshot.addedAtMs)
        XCTAssertNotEqual(composed, decomposed)
        XCTAssertNotEqual(envelope([], legacy: [composed.headword]), envelope([], legacy: [decomposed.headword]))
        let localSave = row(save, parent: nil, snapshot: composed)
        let collision = row(save, parent: nil, snapshot: decomposed)
        XCTAssertEqual(plan(envelope([localSave]), envelope([collision]), identity: save.identity,
                            evidence: .knownTip(operationId: saveID, liveSnapshot: composed)), .unresolved(.collidingOperation))
        XCTAssertEqual(plan(envelope([localSave]), envelope([localSave]), identity: save.identity,
                            evidence: .knownTip(operationId: saveID, liveSnapshot: decomposed)), .unresolved(.localEvidence))
        XCTAssertNil(QualifiedFavoriteOperationCodec.encode(envelope([save, row(delete, parent: saveID, snapshot: composed)])))
        XCTAssertNil(QualifiedFavoriteOperationCodec.encode(envelope([save, save])))
        XCTAssertNil(QualifiedFavoriteOperationCodec.encode(envelope([row(save, parent: deleteID), delete])))
        XCTAssertNil(QualifiedFavoriteOperationCodec.encode(envelope([row(delete, parent: nil)])))
        XCTAssertNotNil(QualifiedFavoriteOperationCodec.encode(envelope([delete])))
    }
}
