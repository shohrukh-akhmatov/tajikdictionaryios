import SwiftData
import XCTest
@testable import TajikDictionary

final class GradedReaderPersonalCoverageTests: XCTestCase {
    @MainActor
    private func card(_ id: Int64, _ lang: String, _ word: String, mastery: Int = 0,
                      stability: Double = 0, skipped: Bool = false, state: String = "LEARNING",
                      suspended: Bool = false) -> FlashcardProgress {
        FlashcardProgress(entryId: id, lang: lang, headword: word, preview: "",
            masteryStage: mastery, stabilityDays: stability, isKnownSkipped: skipped,
            vocabState: state, isSuspended: suspended)
    }

    @MainActor
    func testEnglishCoverageExcludesOtherLanguagesAndEitherSuspensionSignal() {
        let rows = [
            card(1, "en", "book", state: "KNOWN"),
            card(2, "uz", "house", state: "KNOWN"),
            card(3, "tg", "window", mastery: 4),
            card(4, "ru", "street", stability: 10),
            card(5, "en", "river", state: "REVIEW", suspended: true),
            card(6, "en", "tree", mastery: 4, state: VocabState.suspended.rawValue),
            card(7, "EN", "mountain", skipped: true),
            card(8, "en", "garden", mastery: 1, stability: 1),
            card(9, "en", "forest", skipped: true),
            card(10, "en", "bridge", state: "REVIEW"),
            card(11, "en", "station", stability: 5),
            card(12, "en", "school", mastery: 2),
        ]
        let keys = KnownCoverageCalculator.knownKeys(from: rows)
        XCTAssertEqual(keys, ["book", "forest", "bridge", "station", "school"])
        let story = GradedStory(id: "fixture", level: "A1", title: "Fixture", genre: "test",
            text: "book house", wordCount: 2, targetWords: [], questions: [], connectedSpeechNotes: [], tokens: [])
        XCTAssertEqual(KnownCoverageCalculator.estimateCoverage(story: story, knownKeys: keys, vocabFloorRank: 0), 50)
    }

    @MainActor
    func testAllPersonalQueryCollectionsRequireExactMountedContextAndLiveRows() throws {
        let container = try ModelContainer(for: FlashcardProgress.self, ChunkCardRecord.self, GradedStoryProgressRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let mounted = ModelContext(container), foreign = ModelContext(container)
        mounted.autosaveEnabled = false
        foreign.autosaveEnabled = false
        let known = card(1, "en", "book", state: "KNOWN"), stale = card(2, "en", "house", state: "KNOWN")
        let chunk = ChunkCardRecord(phrase: "a phrase", normalizedKey: "a phrase")
        let staleChunk = ChunkCardRecord(phrase: "other phrase", normalizedKey: "other phrase")
        let completed = GradedStoryProgressRecord(storyId: "story", completed: true, comprehensionScore: 100)
        let staleProgress = GradedStoryProgressRecord(storyId: "other", completed: true, comprehensionScore: 100)
        mounted.insert(known); mounted.insert(chunk); mounted.insert(completed)
        foreign.insert(stale); foreign.insert(staleChunk); foreign.insert(staleProgress)
        func admitted(cards: [FlashcardProgress] = [], chunks: [ChunkCardRecord] = [],
                      progress: [GradedStoryProgressRecord] = [], owner: Bool = true,
                      guest: Bool = false) -> Bool {
            GradedReaderPersonalRowsAdmission.permits(ownerCurrent: owner, publicReadOnly: guest,
                context: mounted, cards: cards, chunks: chunks, progress: progress)
        }
        XCTAssertTrue(admitted(cards: [known], chunks: [chunk], progress: [completed]))
        XCTAssertFalse(admitted(cards: [known, stale], chunks: [chunk], progress: [completed]))
        XCTAssertFalse(admitted(cards: [known], chunks: [chunk, staleChunk], progress: [completed]))
        XCTAssertFalse(admitted(cards: [known], chunks: [chunk], progress: [completed, staleProgress]))
        XCTAssertFalse(admitted(cards: [known], chunks: [chunk], progress: [completed], owner: false))
        XCTAssertFalse(admitted(cards: [known], chunks: [chunk], progress: [completed], guest: true))
        XCTAssertTrue(admitted()) // empty, genuinely mounted owner
        try mounted.save()
        mounted.delete(completed)
        XCTAssertFalse(admitted(cards: [known], chunks: [chunk], progress: [completed]))
    }
}
