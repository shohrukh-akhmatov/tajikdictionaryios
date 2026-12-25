import Foundation
import XCTest
@testable import TajikDictionary

final class FavoritesBackupImportPreflightTests: XCTestCase {
    private typealias Preflight = FavoritesBackupImportPreflight

    private func data(_ raw: String) -> Data { Data(raw.utf8) }

    private func assertRefused(_ raw: String, file: StaticString = #filePath, line: UInt = #line) {
        guard case .refused = Preflight.inspect(data(raw)) else {
            XCTFail("Malformed or unsupported hierarchy was admitted", file: file, line: line)
            return
        }
    }

    private func assertLegacy(
        _ raw: String, _ kind: Preflight.LegacyKind, file: StaticString = #filePath, line: UInt = #line
    ) {
        let original = data(raw)
        XCTAssertEqual(Preflight.inspect(original), .legacyUnresolved(kind, original: original),
                       file: file, line: line)
    }

    func testActualEncodedFavoritesAndProfileEnvelopeAreOpaque() throws {
        let row = FavoritesBackup.Record(entryId: 42, lang: "tg", headword: "китоб", preview: "book", addedAt: 7)
        let encoded = try FavoritesBackup.encodeRecords([row], exportedAtMs: 100)
        XCTAssertEqual(Preflight.inspect(encoded), .legacyUnresolved(.singleV1V2(version: .v1), original: encoded))

        let profile = FavoritesBackup.ProfileEntryBackup(
            profile: LearnerProfile.defaultProfile(), settings: .init(),
            favorites: [row], flashcards: [], dailyLogs: [], deletedFavoriteIds: [42]
        )
        let profiles = try FavoritesBackup.encodeProfiles(
            profiles: [profile], activeProfileId: profile.profile.id,
            exportedAt: Date(timeIntervalSince1970: 1)
        )
        XCTAssertEqual(Preflight.inspect(profiles), .legacyUnresolved(.profilesV1(version: .v1), original: profiles))
        XCTAssertTrue(Preflight.isValidatedProfileExport(profiles))
        XCTAssertFalse(Preflight.isValidatedProfileExport(encoded))
        let historical = try JSONEncoder().encode([row])
        XCTAssertEqual(Preflight.inspect(historical), .legacyUnresolved(.favoritesArray, original: historical))
    }

    func testExportConfirmationRejectsOversizedOrOverComplexProfileEnvelope() {
        let head = "{\"format\":\"tajikdictionary.profile-backup\",\"version\":1,\"profiles\":[],\"future\":"
        let oversized = data(head + "\"" + String(repeating: "x", count: Preflight.maxBytes) + "\"}")
        XCTAssertFalse(Preflight.isValidatedProfileExport(oversized))
        let overComplex = data(head + "[" + String(repeating: "0,", count: Preflight.maxNodes) + "0]}")
        XCTAssertLessThan(overComplex.count, Preflight.maxBytes)
        XCTAssertFalse(Preflight.isValidatedProfileExport(overComplex))
    }

    func testExportRowBudgetMatchesConservativeMandatoryFieldBounds() throws {
        let row = FavoritesBackup.Record(entryId: 0, lang: "", headword: "", preview: "", addedAt: 0)
        let bytes = try JSONEncoder().encode(row)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let favorite = Preflight.ProfileExportRowBudget.Row.favorite.minimum
        XCTAssertEqual(fields.count + 1, favorite.nodes)
        XCTAssertGreaterThanOrEqual(bytes.count, favorite.bytes)
        XCTAssertEqual(Preflight.ProfileExportRowBudget.Row.allCases.map { $0.minimum.nodes },
                       [6, 23, 8, 12, 17, 10])
        XCTAssertEqual(Preflight.ProfileExportRowBudget.Row.allCases.map { $0.minimum.bytes },
                       [59, 359, 117, 189, 256, 125])
    }

    func testExportRowBudgetRejectsOnlyExceededLowerBoundAndDoesNotOverflow() {
        typealias Budget = Preflight.ProfileExportRowBudget
        for row in Budget.Row.allCases {
            var budget = Budget()
            let admitted = budget.maximumRows(of: row)
            XCTAssertGreaterThan(admitted, 0)
            XCTAssertFalse(budget.consume(Int.max, of: row))
            XCTAssertFalse(budget.consume(-1, of: row))
            XCTAssertEqual(budget.remainingNodes, Preflight.maxNodes)
            XCTAssertEqual(budget.remainingBytes, Preflight.maxBytes)
            XCTAssertTrue(budget.consume(admitted, of: row))
            XCTAssertFalse(budget.consume(1, of: row))
            XCTAssertTrue(budget.consume(0, of: row))
        }
    }

    func testExportRowBudgetCombinesCountsAcrossProfilesAndKinds() {
        var budget = Preflight.ProfileExportRowBudget()
        XCTAssertTrue(budget.consume(5_000, of: .flashcard))
        XCTAssertTrue(budget.consume(20_000, of: .favorite))
        XCTAssertEqual(budget.remainingNodes, Preflight.maxNodes - 5_000 * 23 - 20_000 * 6)
        XCTAssertEqual(budget.remainingBytes, Preflight.maxBytes - 5_000 * 359 - 20_000 * 59)
        let additional = budget.maximumRows(of: .grammarTopic)
        XCTAssertFalse(budget.consume(additional + 1, of: .grammarTopic))
        XCTAssertTrue(budget.consume(additional, of: .grammarTopic))
    }

    func testKnownLegacyAbsentVersionAndOpaqueUnknownFieldsRemainExact() {
        assertLegacy(#"[{"entryId":42,"unknown":-1.2e+99}]"#, .favoritesArray)
        assertLegacy("[]", .favoritesArray)
        assertLegacy(" \n{\"favorites\":[],\"unknown\":{\"raw\":-0.5E-7,\"flag\":true,\"no\":false,\"none\":null}}\t", .singleV1V2(version: .absent))
        assertLegacy(#"{"version":1,"exportedAt":7,"favorites":[],"future":{"caf\u00e9":1,"cafe\u0301":2}}"#, .singleV1V2(version: .v1))
        assertLegacy(#"{"version":2,"favorites":[],"flashcards":null,"dailyLogs":null,"placement":null}"#, .singleV1V2(version: .v2))
        assertLegacy(#"{"profiles":[]}"#, .profilesV1(version: .absent))
        assertLegacy(#"{"format":"tajikdictionary.profile-backup","version":1,"profiles":[{"profile":{"id":"незнакомый"},"settings":{},"favorites":[],"progress":[],"deletedFavoriteIds":[42],"future":"\ud83d\ude00"}],"activeProfileId":null,"app":null}"#, .profilesV1(version: .v1))
        assertLegacy(#"{"version":1,"profiles":[{"progress":[],"flashcards":[]}]}"#, .profilesV1(version: .v1))
        assertLegacy(#"{"profiles":[{"placement":"unknown nested legacy field","diagnosticPlacement":false}]}"#, .profilesV1(version: .absent))
        // Same numeric ID in two learner snapshots and a tombstone: none of
        // these are resolved, adopted, rewritten, filtered or merged here.
        assertLegacy(#"{"format":"tajikdictionary.profile-backup","version":1,"exportedAt":1700000000000,"activeProfileId":"learner-A","profiles":[{"profile":{"id":"learner-A","kind":"adult","createdAt":1},"favorites":[{"entryId":42,"lang":"tg","headword":"old-word","preview":"old meaning","addedAt":100}],"progress":[{"entryId":42,"lang":"tg","headword":"old-word","preview":"old meaning","repetitions":7,"masteryStage":2,"stabilityDays":4.5,"nextReviewAt":1700000001000,"productionReps":3,"isSuspended":0}],"dailyLogs":[{"dateKey":"2026-12-01","wordsReviewed":4}],"deletedFavoriteIds":[42,43],"deletedFavoriteTombstones":{"42":99},"futureField":{"unknown":"retain exactly","n":1.25e2}},{"profile":{"id":"learner-B","kind":"child","createdAt":2},"favorites":[{"entryId":42,"lang":"tg","headword":"other-word","preview":"other meaning","addedAt":200}]}],"futureRoot":{"x":"keep"}}"#, .profilesV1(version: .v1))
    }

    func testQualifiedV3OnlyUsesActualExactCodecAndCannotDowngrade() throws {
        let raw = #"{"format":"jahon-qualified-favorite-operations","version":3,"qualifiedFavoriteVersion":2,"learnerIncarnation":"11111111-1111-1111-1111-111111111111","operations":[],"legacyUnresolved":["old:42"]}"#
        let original = data(raw)
        let qualified = try XCTUnwrap(QualifiedFavoriteOperationCodec.decode(original))
        XCTAssertEqual(Preflight.inspect(original), .qualified(qualified, original: original))
        for mutation in [
            raw.replacingOccurrences(of: #""version":3"#, with: #""version":4"#),
            raw.replacingOccurrences(of: #""qualifiedFavoriteVersion":2"#, with: #""qualifiedFavoriteVersion":1"#),
            String(raw.dropLast()) + #","favorites":[]}"#,
            raw.replacingOccurrences(of: #""operations":[]"#, with: #""operations":null"#),
            #"{"version":3,"favorites":[]}"#,
            #"{"version":2,"favorites":[],"qualifiedFavoriteVersion":2}"#,
            #"{"version":1,"profiles":[],"operations":[]}"#,
            #"{"format":"jahon-qualified-favorite-operations","version":1,"favorites":[]}"#
        ] { assertRefused(mutation) }
    }

    func testHybridMalformedContainerAndExactVersionRejection() {
        for raw in [
            #"{"version":1,"favorites":[],"profiles":[]}"#,
            #"{"format":"tajikdictionary.profile-backup","version":1,"profiles":[],"dailyLogs":null}"#,
            #"{"favorites":[],"activeProfileId":null}"#,
            #"{"format":"unknown","version":1,"favorites":[]}"#,
            #"{"format":null,"version":1,"favorites":[]}"#,
            #"{"favorites":[],"version":"1"}"#, #"{"favorites":[],"version":1.0}"#,
            #"{"favorites":[],"version":1e0}"#, #"{"favorites":[],"version":true}"#,
            #"{"favorites":[],"version":null}"#, #"{"favorites":[],"version":01}"#,
            #"{"favorites":[],"version":-1}"#, #"{"favorites":null}"#, #"{"favorites":{}}"#,
            #"{"favorites":[1]}"#, #"{"favorites":[],"dailyLogs":[null]}"#,
            #"{"profiles":[false]}"#, #"{"profiles":[{"profile":[]}]}"#,
            #"{"profiles":[{"favorites":null}]}"#, #"{"profiles":[{"deletedFavoriteTombstones":[]}]}"#,
            #"{"profiles":[],"app":[]}"#, #"{"profiles":[],"activeProfileId":8}"#,
            #"[null]"#, #"[1]"#, "true", "null", "1", "{}"
        ] { assertRefused(raw) }
    }

    func testDuplicateTrailingAndInvalidUnicodeOrSyntaxFailClosed() {
        for raw in [
            #"{"favorites":[],"favorites":[]}"#,
            #"{"favorites":[],"favo\u0072ites":[]}"#,
            #"{"favorites":[],"unknown":{"x":1,"\u0078":2}}"#,
            #"[{"x":1,"x":2}]"#,
            #"{"favorites":[],"unknown":[{"x":1,"x":2}]}"#,
            #"{"favorites":[]}{}"#, #"{"favorites":[]} trailing"#,
            #"{"favorites":[],"unknown":"\ud800"}"#,
            #"{"favorites":[],"unknown":"\udc00"}"#,
            #"{"favorites":[],"unknown":"\ud800\u0041"}"#,
            #"{"favorites":[],"unknown":1.}"#,
            #"{"favorites":[],"unknown":2e+}"#,
            #"{"favorites":[],}"#, "[{},]"
        ] { assertRefused(raw) }
        let invalidUTF8 = data(#"{"favorites":[],"unknown":""#) + Data([0xC0, 0xAF]) + data(#""}"#)
        guard case .refused = Preflight.inspect(invalidUTF8) else {
            XCTFail("Invalid UTF-8 was admitted")
            return
        }
    }

    func testBoundsRejectWithoutTruncatingOrRewritingOriginal() {
        let oversized = Data(repeating: 0x20, count: Preflight.maxBytes + 1)
        XCTAssertEqual(Preflight.inspect(oversized), .refused(.tooLarge))
        let deep = #"{"favorites":[],"future":"# + String(repeating: "[", count: Preflight.maxDepth + 1)
            + "null" + String(repeating: "]", count: Preflight.maxDepth + 1) + "}"
        assertRefused(deep)
        // The root object is already one container; empty innermost
        // arrays/objects count too, even when they have no scalar children.
        func nestedArrays(_ count: Int) -> String {
            #"{"favorites":[],"future":"# + String(repeating: "[", count: count)
                + String(repeating: "]", count: count) + "}"
        }
        func nestedObjects(_ count: Int) -> String {
            #"{"favorites":[],"future":"# + String(repeating: #"{"x":"#, count: count - 1)
                + "{}" + String(repeating: "}", count: count - 1) + "}"
        }
        assertLegacy(nestedArrays(Preflight.maxDepth - 1), .singleV1V2(version: .absent))
        assertRefused(nestedArrays(Preflight.maxDepth))
        assertLegacy(nestedObjects(Preflight.maxDepth - 1), .singleV1V2(version: .absent))
        assertRefused(nestedObjects(Preflight.maxDepth))
        let tooManyNodes = #"{"favorites":[],"future":["# + String(repeating: "0,", count: Preflight.maxNodes)
            + "0]}"
        assertRefused(tooManyNodes)
    }
}
