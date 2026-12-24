import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

/// Synthetic file-backed fixtures only. Actual writer, not a second reducer.
@MainActor
final class StudyClassicOwnedWriterTests: XCTestCase {
    private enum Abort: Error { case beforeSave }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let card = StudyCard(entryId: 7, language: .tajik, headword: "fixture", preview: "meaning")

    private func proof(_ card: StudyCard) -> QualifiedFavoriteSnapshotProof {
        .init(identity: .init(packageSha256: String(repeating: "a", count: 64),
                              entryID: card.entryId, rowFingerprint: String(repeating: "b", count: 64)),
              lang: card.language.rawValue, headword: card.headword, preview: card.preview,
              previewTarget: "en", mode: .tjEn)
    }

    private func fixture() throws -> (URL, ModelContainer) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ClassicStudy-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        let schema = Schema([FlashcardProgress.self, DailyStudyLog.self, FavoriteItem.self])
        return (dir, try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, url: dir.appendingPathComponent("fixture.store"), cloudKitDatabase: .none)
        ]))
    }

    private func reader(_ container: ModelContainer) -> ModelContext {
        let read = ModelContext(container)
        read.autosaveEnabled = false
        return read
    }

    func testCommittedFirstFailureDoesNotClaimLearnedOrXPAndDuplicateDenied() throws {
        let (dir, store) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let item = StudyOwnedDeckCard(card: card, preimage: nil)
        try StudyClassicOwnedWriter.commit(item, proof: proof(card), rating: .again,
            responseMs: 1200, now: now, container: store, authorize: { true })
        let read = reader(store)
        let rows = try read.fetch(FetchDescriptor<FlashcardProgress>())
        let logs = try read.fetch(FetchDescriptor<DailyStudyLog>())
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.headword, card.headword)
        XCTAssertEqual(rows.first?.preview, card.preview)
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(logs.first?.wordsReviewed, 1)
        XCTAssertEqual(logs.first?.wordsLearned, 0)
        XCTAssertEqual(logs.first?.xpEarned, 0)
        XCTAssertEqual(logs.first?.correctReviews, 0)
        XCTAssertThrowsError(try StudyClassicOwnedWriter.commit(item, proof: proof(card), rating: .good,
            responseMs: 1200, now: now, container: store, authorize: { true }))
        XCTAssertEqual(try reader(store).fetch(FetchDescriptor<DailyStudyLog>()).first?.wordsReviewed, 1)
    }

    func testChangedPreimageOrProofAndPreSaveFailureDoNotWrite() throws {
        let (dir, store) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let seed = reader(store)
        let row = FlashcardProgress(entryId: card.entryId, lang: card.language.rawValue,
                                    headword: card.headword, preview: card.preview,
                                    repetitions: 3, stabilityDays: 4, difficulty: 4.5)
        seed.insert(row)
        try seed.save()
        let item = StudyOwnedDeckCard(card: card, preimage: StudyStoredProgress(row))
        let wrong = StudyCard(entryId: card.entryId, language: card.language,
                              headword: card.headword, preview: "different sense")
        XCTAssertThrowsError(try StudyClassicOwnedWriter.commit(item, proof: proof(wrong), rating: .good,
            responseMs: 1000, now: now, container: store, authorize: { true }))
        XCTAssertThrowsError(try StudyClassicOwnedWriter.commit(item, proof: proof(card), rating: .good,
            responseMs: 1000, now: now, container: store, authorize: { true },
            beforeSave: { throw Abort.beforeSave }))
        row.repetitions = 4
        try seed.save()
        XCTAssertThrowsError(try StudyClassicOwnedWriter.commit(item, proof: proof(card), rating: .good,
            responseMs: 1000, now: now, container: store, authorize: { true }))
        let read = reader(store)
        XCTAssertEqual(try read.fetch(FetchDescriptor<FlashcardProgress>()).first?.repetitions, 4)
        XCTAssertEqual(try read.fetch(FetchDescriptor<FlashcardProgress>()).first?.preview, card.preview)
        XCTAssertTrue(try read.fetch(FetchDescriptor<DailyStudyLog>()).isEmpty)
    }

    func testRevokedOwnerWriterAndExactReviewToken() throws {
        let (dir, store) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        var current = true
        let item = StudyOwnedDeckCard(card: card, preimage: nil)
        XCTAssertThrowsError(try StudyClassicOwnedWriter.commit(item, proof: proof(card), rating: .good,
            responseMs: 1000, now: now, container: store, authorize: { current },
            beforeSave: { current = false }))
        XCTAssertTrue(try reader(store).fetch(FetchDescriptor<FlashcardProgress>()).isEmpty)
        XCTAssertTrue(try reader(store).fetch(FetchDescriptor<DailyStudyLog>()).isEmpty)
        let visit = UUID(), generation = UUID()
        let token = StudyReviewToken(visit: visit, generation: generation, index: 0, card: card)
        XCTAssertTrue(token.matches(visit: visit, generation: generation, index: 0, card: card))
        XCTAssertFalse(token.matches(visit: UUID(), generation: generation, index: 0, card: card))
        XCTAssertFalse(token.matches(visit: visit, generation: UUID(), index: 0, card: card))
        XCTAssertFalse(token.matches(visit: visit, generation: generation, index: 1, card: card))
        XCTAssertFalse(token.matches(visit: nil, generation: generation, index: 0, card: card))
        XCTAssertFalse(token.matches(visit: visit, generation: generation, index: 0,
            card: StudyCard(entryId: card.entryId, language: card.language, headword: card.headword, preview: "other")))
    }
    func testKnownStateWithoutManualSkipIsHeld() throws {
        let (dir, store) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let seed = reader(store)
        let row = FlashcardProgress(entryId: card.entryId, lang: card.language.rawValue,
            headword: card.headword, preview: card.preview,
            repetitions: 7, masteryStage: 4, stabilityDays: 24,
            isKnownSkipped: false, vocabState: VocabState.known.rawValue)
        seed.insert(row)
        try seed.save()
        let preimage = StudyStoredProgress(row)
        XCTAssertThrowsError(try StudyClassicOwnedWriter.commit(
            .init(card: card, preimage: preimage), proof: proof(card), rating: .good,
            responseMs: 1000, now: now, container: store, authorize: { true }))
        let after = reader(store)
        XCTAssertEqual(try after.fetch(FetchDescriptor<FlashcardProgress>()).first.map(StudyStoredProgress.init), preimage)
        XCTAssertTrue(try after.fetch(FetchDescriptor<DailyStudyLog>()).isEmpty)
    }

    func testConflictingOrChangedFavoriteBlocksNumericCardAndExactFavoriteIsPreserved() throws {
        let (dir, store) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let seed = reader(store)
        let favorite = FavoriteItem(entryId: card.entryId, lang: card.language.rawValue,
            headword: card.headword, preview: "different meaning", addedAt: now)
        seed.insert(favorite)
        try seed.save()
        let conflict = StudyStoredFavorite(favorite)
        XCTAssertThrowsError(try StudyClassicOwnedWriter.commit(
            .init(card: card, preimage: nil, favorite: conflict), proof: proof(card), rating: .good,
            responseMs: 1000, now: now, container: store, authorize: { true }))
        XCTAssertThrowsError(try StudyClassicOwnedWriter.commit(
            .init(card: card, preimage: nil), proof: proof(card), rating: .good,
            responseMs: 1000, now: now, container: store, authorize: { true }))
        XCTAssertTrue(try reader(store).fetch(FetchDescriptor<FlashcardProgress>()).isEmpty)
        XCTAssertTrue(try reader(store).fetch(FetchDescriptor<DailyStudyLog>()).isEmpty)
        // External fixture update changes the old preimage. No stale
        // action may consume it merely because the ID is unchanged.
        favorite.preview = card.preview
        try seed.save()
        XCTAssertThrowsError(try StudyClassicOwnedWriter.commit(
            .init(card: card, preimage: nil, favorite: conflict), proof: proof(card), rating: .good,
            responseMs: 1000, now: now, container: store, authorize: { true }))
        let current = StudyStoredFavorite(favorite)
        try StudyClassicOwnedWriter.commit(.init(card: card, preimage: nil, favorite: current),
            proof: proof(card), rating: .good, responseMs: 1000, now: now,
            container: store, authorize: { true })
        let after = reader(store)
        XCTAssertEqual(try after.fetch(FetchDescriptor<FavoriteItem>()).first.map(StudyStoredFavorite.init), current)
        XCTAssertEqual(try after.fetch(FetchDescriptor<FlashcardProgress>()).first?.preview, card.preview)
        XCTAssertEqual(try after.fetch(FetchDescriptor<DailyStudyLog>()).first?.wordsReviewed, 1)
    }

}
