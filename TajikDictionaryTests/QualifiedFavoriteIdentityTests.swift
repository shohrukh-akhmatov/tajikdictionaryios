import Foundation
import SQLite3
import XCTest
@testable import TajikDictionary

final class QualifiedFavoriteIdentityTests: XCTestCase {
    private let expected = "36a0013ffe72a6daf0da775b257c8e690ae545eedd1287af7fbf9e7fbf7487ae"
    private let entry = FavoriteEntryFingerprint.Entry(id: 42, lang: "tg", headword: "китоб", pos: nil)
    private let first = FavoriteEntryFingerprint.Relation(id: 7, targetID: 91, lang: "en",
        headword: "book", pos: "n", position: 0, note: nil)
    private let second = FavoriteEntryFingerprint.Relation(id: 11, targetID: 92, lang: "ru",
        headword: "книга", pos: nil, position: 1, note: "")

    func testSharedCanonicalVectorAndStrictIdentity() throws {
        XCTAssertEqual(FavoriteEntryFingerprint.make(entry: entry, relations: [first, second]), expected)
        XCTAssertNil(FavoriteEntryFingerprint.make(entry: entry, relations: [second, first]))
        XCTAssertNil(FavoriteEntryFingerprint.make(entry: entry, relations: [first, first]))
        XCTAssertNil(FavoriteEntryFingerprint.make(entry: entry, relations: []))
        let sameTarget = FavoriteEntryFingerprint.Relation(id: 11, targetID: 91, lang: "en",
            headword: "book", pos: "n", position: 1, note: nil)
        XCTAssertNil(FavoriteEntryFingerprint.make(entry: entry, relations: [first, sameTarget]))
        let nilNote = FavoriteEntryFingerprint.Relation(id: 11, targetID: 92, lang: "ru",
            headword: "книга", pos: nil, position: 1, note: nil)
        XCTAssertNotEqual(FavoriteEntryFingerprint.make(entry: entry, relations: [first, nilNote]), expected)
        let bad = FavoriteEntryFingerprint.Entry(id: 42, lang: "xx", headword: "китоб", pos: nil)
        XCTAssertNil(FavoriteEntryFingerprint.make(entry: bad, relations: [first, second]))
        let blank = FavoriteEntryFingerprint.Entry(id: 42, lang: "tg", headword: " \t\n", pos: nil)
        XCTAssertNil(FavoriteEntryFingerprint.make(entry: blank, relations: [first, second]))
        XCTAssertFalse(FavoriteEntryFingerprint.isValidID(9_007_199_254_740_992))
    }

    private func syntheticDatabase(_ extra: String = "", encoding: String = "UTF-8") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("favorite-fixture-\(UUID()).sqlite")
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw CocoaError(.fileWriteUnknown)
        }
        defer { sqlite3_close(handle) }
        let sql = """
        PRAGMA encoding = '\(encoding)';
        CREATE TABLE entries(id INTEGER PRIMARY KEY, lang TEXT, headword TEXT, pos TEXT);
        CREATE TABLE translations(id INTEGER PRIMARY KEY, from_id INTEGER, to_id INTEGER, position INTEGER, note TEXT);
        INSERT INTO entries VALUES(42,'tg','китоб',NULL),(91,'en','book','n'),(92,'ru','книга',NULL);
        INSERT INTO translations VALUES(11,42,92,1,''),(7,42,91,0,NULL);
        \(extra)
        """
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw CocoaError(.fileWriteUnknown)
        }
        return url
    }

    func testActualRawSQLReadsFullOrderedRelationsAndRejectsMalformedRows() throws {
        let normal = try syntheticDatabase()
        defer { try? FileManager.default.removeItem(at: normal) }
        XCTAssertEqual(try DictionaryRepository.favoriteRowFingerprint(in: SQLiteDatabase(path: normal.path), entryID: 42), expected)
        let utf16 = try syntheticDatabase(encoding: "UTF-16le")
        defer { try? FileManager.default.removeItem(at: utf16) }
        XCTAssertNil(try DictionaryRepository.favoriteRowFingerprint(in: SQLiteDatabase(path: utf16.path), entryID: 42))
        for sql in [
            "UPDATE entries SET headword=CAST(x'610062' AS TEXT) WHERE id=42;",
            "UPDATE entries SET headword=CAST(x'FF' AS TEXT) WHERE id=42;",
            "UPDATE translations SET to_id=99 WHERE id=11;",
            "UPDATE translations SET position=1.5 WHERE id=11;",
            "UPDATE translations SET to_id=91 WHERE id=11;",
            "UPDATE entries SET lang='xx' WHERE id=92;",
        ] {
            let url = try syntheticDatabase(sql)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertNil(try DictionaryRepository.favoriteRowFingerprint(in: SQLiteDatabase(path: url.path), entryID: 42), sql)
        }
    }

    func testCustomDatabaseCannotQualifyEvenWithValidRowFingerprint() async throws {
        let url = try syntheticDatabase()
        defer { try? FileManager.default.removeItem(at: url) }
        let repository = try DictionaryRepository(databaseURL: url)
        let identity = try await repository.qualifiedFavoriteIdentity(entryID: 42)
        XCTAssertNil(identity)
    }

    func testActualCanonicalSnapshotFollowsTargetAndDeduplicatedPreviewOrder() throws {
        let url = try syntheticDatabase("""
            INSERT INTO entries VALUES(93,'en','volume',NULL),(94,'en','book',NULL),
                (95,'en','tome',NULL),(96,'en','text',NULL),(97,'en','omitted',NULL);
            INSERT INTO translations VALUES(8,42,93,1,NULL),(9,42,94,2,NULL),
                (10,42,95,1,NULL),(12,42,96,3,NULL),(13,42,97,4,NULL);
            """)
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try SQLiteDatabase(path: url.path)
        XCTAssertNotNil(try DictionaryRepository.favoriteRowFingerprint(in: db, entryID: 42))
        let selected = try XCTUnwrap(DictionaryRepository.favoriteSnapshotFields(
            in: db, entryID: 42, mode: .tjEn, previewTarget: .english))
        XCTAssertEqual(selected.lang, "tg")
        XCTAssertEqual(selected.headword, "китоб")
        XCTAssertEqual(selected.previewTarget, "en")
        XCTAssertEqual(selected.preview, "book, volume, tome, text")
        XCTAssertTrue(selected.matchesDisplayed(lang: "tg", headword: "китоб", preview: selected.preview))
        XCTAssertFalse(selected.matchesDisplayed(lang: "tg", headword: "китоб", preview: "book, volume, book, tome"))
        let russian = try XCTUnwrap(DictionaryRepository.favoriteSnapshotFields(
            in: db, entryID: 42, mode: .tjRu, previewTarget: .russian))
        XCTAssertEqual(russian.preview, "книга")
        XCTAssertNil(try DictionaryRepository.favoriteSnapshotFields(in: db, entryID: 42, mode: .tjEn, previewTarget: .russian))
        XCTAssertNil(try DictionaryRepository.favoriteSnapshotFields(in: db, entryID: 42, mode: .tjEn, previewTarget: .tajik))
        XCTAssertNil(try DictionaryRepository.favoriteSnapshotFields(in: db, entryID: 42, mode: .ruEn, previewTarget: .english))
        XCTAssertNil(try DictionaryRepository.favoriteSnapshotFields(in: db, entryID: 43, mode: .tjEn, previewTarget: .english))
    }

    func testSnapshotRejectsRawUnicodeMismatchAndBlankOrInvalidPreview() throws {
        let url = try syntheticDatabase("""
            UPDATE entries SET headword='caf'||char(233) WHERE id=42;
            UPDATE entries SET headword='caf'||char(233) WHERE id=91;
            """)
        defer { try? FileManager.default.removeItem(at: url) }
        let selected = try XCTUnwrap(DictionaryRepository.favoriteSnapshotFields(
            in: SQLiteDatabase(path: url.path), entryID: 42, mode: .tjEn, previewTarget: .english))
        let equivalent = "cafe\u{0301}"
        XCTAssertEqual(selected.headword, equivalent)
        XCTAssertFalse(selected.matchesDisplayed(lang: "tg", headword: equivalent, preview: selected.preview))
        XCTAssertFalse(selected.matchesDisplayed(lang: "tg", headword: selected.headword, preview: equivalent))
        for update in [
            "UPDATE entries SET headword=char(160) WHERE id=91;",
            "UPDATE entries SET headword=CAST(x'610062' AS TEXT) WHERE id=91;",
            "DELETE FROM translations WHERE to_id=91;",
        ] {
            let malformed = try syntheticDatabase(update)
            defer { try? FileManager.default.removeItem(at: malformed) }
            XCTAssertNil(try DictionaryRepository.favoriteSnapshotFields(
                in: SQLiteDatabase(path: malformed.path), entryID: 42, mode: .tjEn, previewTarget: .english))
        }
    }

    func testCanonicalSnapshotSupportsReverseAndNonTajikPairWithoutLegacyFallback() throws {
        let url = try syntheticDatabase("""
            INSERT INTO entries VALUES(93,'uz','kitob',NULL);
            INSERT INTO translations VALUES(21,91,42,0,NULL),(22,91,92,1,NULL),
                (23,93,92,0,NULL),(24,93,42,1,NULL);
            """)
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try SQLiteDatabase(path: url.path)
        let reverse = try XCTUnwrap(DictionaryRepository.favoriteSnapshotFields(
            in: db, entryID: 91, mode: .tjEn, previewTarget: .tajik))
        XCTAssertEqual(reverse.preview, "китоб")
        let enRu = try XCTUnwrap(DictionaryRepository.favoriteSnapshotFields(
            in: db, entryID: 91, mode: .ruEn, previewTarget: .russian))
        XCTAssertEqual(enRu.preview, "книга")
        XCTAssertFalse(enRu.matchesDisplayed(lang: "en", headword: "book", preview: reverse.preview))
        let uzRu = try XCTUnwrap(DictionaryRepository.favoriteSnapshotFields(
            in: db, entryID: 93, mode: .uzRu, previewTarget: .russian))
        XCTAssertEqual(uzRu.preview, "книга")
        XCTAssertNil(try DictionaryRepository.favoriteSnapshotFields(in: db, entryID: 93, mode: .uzRu, previewTarget: .tajik))
    }

    func testCustomDatabaseCannotReturnQualifiedDisplayedSnapshot() async throws {
        let url = try syntheticDatabase()
        defer { try? FileManager.default.removeItem(at: url) }
        let repo = try DictionaryRepository(databaseURL: url)
        let proof = try await repo.qualifiedFavoriteSnapshot(entryID: 42, mode: .tjEn, previewTarget: .english,
                                                            displayedLang: "tg", displayedHeadword: "китоб",
                                                            displayedPreview: "book")
        XCTAssertNil(proof)
    }

    func testFileStampHashAndSidecarRevocation() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("favorite-pin-\(UUID()).sqlite")
        let sidecar = URL(fileURLWithPath: url.path + "-wal")
        defer {
            try? FileManager.default.removeItem(at: sidecar)
            try? FileManager.default.removeItem(at: url)
        }
        try Data("abc".utf8).write(to: url)
        let stamp = try XCTUnwrap(FavoritePackageFileStamp.capture(url))
        XCTAssertEqual(try stamp.sha256(at: url), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try Data([1]).write(to: sidecar)
        XCTAssertNil(FavoritePackageFileStamp.capture(url))
        XCTAssertNil(try stamp.sha256(at: url))
        try FileManager.default.removeItem(at: sidecar)
        try Data("changed".utf8).write(to: url)
        XCTAssertNotEqual(FavoritePackageFileStamp.capture(url), stamp)
        XCTAssertNil(try stamp.sha256(at: url))
    }
}
