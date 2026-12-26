import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class StudyClassicCandidateStorageTests: XCTestCase {
    private enum Failure: Error { case store }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func fixture() throws -> (URL, ModelContainer) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ClassicStudyCandidateStorage-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        let schema = Schema([FlashcardProgress.self, FavoriteItem.self])
        return (dir, try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, url: dir.appendingPathComponent("fixture.store"),
                               cloudKitDatabase: .none)
        ]))
    }

    private func context(_ store: ModelContainer) -> ModelContext {
        let context = ModelContext(store)
        context.autosaveEnabled = false
        return context
    }

    func testFileBackedPredicatesReturnExactPreimagesAndIgnoreUnrelatedInvalidRows() throws {
        let (dir, store) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let seed = context(store)
        let progress = FlashcardProgress(entryId: 7, lang: "tg", headword: "fixture", preview: "meaning",
                                         repetitions: 3, stabilityDays: 4, difficulty: 4.5)
        let favorite = FavoriteItem(entryId: 7, lang: "tg", headword: "fixture", preview: "different meaning",
                                    addedAt: now)
        let late = FlashcardProgress(entryId: 65, lang: "en", headword: "another", preview: "meaning")
        let unrelated = FlashcardProgress(entryId: -99, lang: "invalid", headword: "", preview: "")
        let unrelatedFavorite = FavoriteItem(entryId: -100, lang: "invalid", headword: "", preview: "", addedAt: now)
        seed.insert(progress)
        seed.insert(favorite)
        seed.insert(late)
        seed.insert(unrelated)
        seed.insert(unrelatedFavorite)
        try seed.save()
        let snapshot = try StudyClassicCandidateStorage.read(
            container: store, candidateIDs: Array(1...65).map(Int64.init))
        let exact = try XCTUnwrap(snapshot.rows(for: 7))
        XCTAssertEqual(exact.progress, StudyStoredProgress(progress))
        XCTAssertEqual(exact.favorite, StudyStoredFavorite(favorite))
        XCTAssertEqual(try XCTUnwrap(snapshot.rows(for: 65)).progress, StudyStoredProgress(late))
        let absent = try XCTUnwrap(snapshot.rows(for: 8))
        XCTAssertNil(absent.progress)
        XCTAssertNil(absent.favorite)
        XCTAssertNil(snapshot.rows(for: -99))
        XCTAssertNil(snapshot.rows(for: -100))
        XCTAssertNil(snapshot.rows(for: 66))
        XCTAssertEqual(try context(store).fetchCount(FetchDescriptor<FlashcardProgress>()), 3)
        XCTAssertEqual(try context(store).fetchCount(FetchDescriptor<FavoriteItem>()), 2)
        XCTAssertFalse(seed.hasChanges)
    }

    func testDuplicateEitherTableExcludesWholeTargetButNotOtherCandidates() throws {
        let (dir, store) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let seed = context(store)
        let p7 = FlashcardProgress(entryId: 7, lang: "tg", headword: "fixture", preview: "meaning")
        let p8 = FlashcardProgress(entryId: 8, lang: "tg", headword: "other", preview: "other meaning")
        let f7 = FavoriteItem(entryId: 7, lang: "tg", headword: "fixture", preview: "meaning", addedAt: now)
        let f9 = FavoriteItem(entryId: 9, lang: "tg", headword: "third", preview: "third meaning", addedAt: now)
        seed.insert(p7); seed.insert(p8); seed.insert(f7); seed.insert(f9)
        try seed.save()
        let a = StudyStoredProgress(p7), b = StudyStoredProgress(p8)
        let c = StudyStoredFavorite(f7), d = StudyStoredFavorite(f9)
        // Repeat exact observations at the real assembler seam. The installed
        // @Attribute(.unique) fixture cannot reliably persist duplicate IDs.
        let snapshot = try StudyClassicCandidateStorage.read(candidateIDs: [7, 8, 9, 10],
            fetchProgress: { _, _ in [a, a, b] }, fetchFavorites: { _, _ in [c, d, d] })
        XCTAssertNil(snapshot.rows(for: 7))
        XCTAssertNil(snapshot.rows(for: 9))
        XCTAssertEqual(try XCTUnwrap(snapshot.rows(for: 8)).progress, b)
        let absent = try XCTUnwrap(snapshot.rows(for: 10))
        XCTAssertNil(absent.progress)
        XCTAssertNil(absent.favorite)
    }

    func testNoPartialSnapshotOnOverflowUnexpectedRowOrThrowingRead() throws {
        let (dir, store) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let seed = context(store)
        let row = FlashcardProgress(entryId: 33, lang: "tg", headword: "fixture", preview: "meaning")
        seed.insert(row)
        try seed.save()
        let copied = StudyStoredProgress(row)
        var favoriteFetches = 0
        XCTAssertThrowsError(try StudyClassicCandidateStorage.read(
            candidateIDs: Array(1...33).map(Int64.init),
            fetchProgress: { ids, limit in
                ids.contains(33) ? Array(repeating: copied, count: limit) : []
            }, fetchFavorites: { _, _ in favoriteFetches += 1; return [] })) {
            XCTAssertEqual($0 as? StudyClassicCandidateStorage.ReadError, .incompleteRead)
        }
        // The first chunk completed but no partial result escaped. The
        // saturated second progress query stopped before its favorite query.
        XCTAssertEqual(favoriteFetches, 1)
        XCTAssertThrowsError(try StudyClassicCandidateStorage.read(candidateIDs: [1],
            fetchProgress: { _, _ in [copied] }, fetchFavorites: { _, _ in [] })) {
            XCTAssertEqual($0 as? StudyClassicCandidateStorage.ReadError, .incompleteRead)
        }
        XCTAssertThrowsError(try StudyClassicCandidateStorage.read(
            candidateIDs: Array(1...33).map(Int64.init),
            fetchProgress: { _, _ in [] }, fetchFavorites: { ids, _ in
                if ids.contains(33) { throw Failure.store }
                return []
            }))
    }

    func testBatchesAreBoundedAndInvalidOrEmptyInputDoesNotQuery() throws {
        typealias Reader = StudyClassicCandidateStorage
        let ids = Array(1...450).map(Int64.init)
        var progressBatches: [[Int64]] = [], favoriteBatches: [[Int64]] = []
        var limits: [Int] = []
        let full = try Reader.read(candidateIDs: ids, fetchProgress: { keys, limit in
            progressBatches.append(keys); limits.append(limit); return []
        }, fetchFavorites: { keys, limit in
            XCTAssertEqual(limit, 2 * keys.count + 1)
            favoriteBatches.append(keys); return []
        })
        XCTAssertEqual(progressBatches, favoriteBatches)
        XCTAssertEqual(progressBatches.count, 15)
        XCTAssertEqual(progressBatches.flatMap { $0 }, ids)
        XCTAssertTrue(progressBatches.allSatisfy { (1...Reader.batchSize).contains($0.count) })
        XCTAssertEqual(limits, progressBatches.map { 2 * $0.count + 1 })
        for id in ids { XCTAssertNotNil(full.rows(for: id)) }

        let neverProgress: ([Int64], Int) throws -> [StudyStoredProgress] = { _, _ in
            XCTFail("unexpected progress fetch"); return []
        }
        let neverFavorites: ([Int64], Int) throws -> [StudyStoredFavorite] = { _, _ in
            XCTFail("unexpected favorite fetch"); return []
        }
        let empty = try Reader.read(candidateIDs: [], fetchProgress: neverProgress, fetchFavorites: neverFavorites)
        XCTAssertNil(empty.rows(for: 1))
        for invalid in [[Int64(0)], [-1], [1, 1], [Int64.max], Array(1...451).map(Int64.init)] {
            XCTAssertThrowsError(try Reader.read(candidateIDs: invalid,
                fetchProgress: neverProgress, fetchFavorites: neverFavorites)) {
                XCTAssertEqual($0 as? Reader.ReadError, .invalidCandidates)
            }
        }
    }
}
