import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

final class TodayDashboardReceiptTests: XCTestCase {
    func testExactVisitOwnerPhysicalStoreModeAndSessionRequired() {
        let tokens = (0..<4).map { _ in NSObject() }
        let activation = UUID(), session = UUID(), visit = UUID(), dictionaryActivation = UUID()
        func receipt(profile: String = "fixture", contextIndex: Int = 1,
                     role: ProfileKind = .adult, ownerEpoch: UUID? = nil,
                     practiceSession: UUID? = nil, currentVisit: UUID? = nil,
                     dictionaryEpoch: UUID? = nil, mode: DictionaryMode = .tjEn) -> TodayDashboardReceipt {
            let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(tokens[0]),
                profileID: profile, createdAtMs: 1, kind: role, activation: ownerEpoch ?? activation,
                contextID: ObjectIdentifier(tokens[contextIndex]), containerID: ObjectIdentifier(tokens[2]))
            let origin = WordGameLaunchOrigin(owner: owner, practiceSessionID: practiceSession ?? session, mode: mode)
            return .init(origin: origin, visit: currentVisit ?? visit,
                         dictionaryModeActivation: dictionaryEpoch ?? dictionaryActivation)
        }
        let expected = receipt()
        XCTAssertTrue(expected.matches(expected))
        XCTAssertFalse(expected.matches(nil))
        XCTAssertFalse(expected.matches(receipt(profile: "other")))
        XCTAssertFalse(expected.matches(receipt(role: .child)))
        XCTAssertFalse(expected.matches(receipt(contextIndex: 3)))
        XCTAssertFalse(expected.matches(receipt(ownerEpoch: UUID())))
        XCTAssertFalse(expected.matches(receipt(practiceSession: UUID())))
        XCTAssertFalse(expected.matches(receipt(currentVisit: UUID())))
        XCTAssertFalse(expected.matches(receipt(dictionaryEpoch: UUID())))
        if let otherMode = DictionaryMode.allCases.first(where: { $0 != .tjEn }) {
            XCTAssertFalse(expected.matches(receipt(mode: otherMode)))
        } else {
            XCTFail("Expected multiple supported study directions")
        }
    }

    func testFirstMountCanAdmitLateExactOriginButCannotRebindReplacement() {
        let tokens = (0..<4).map { _ in NSObject() }
        let activation = UUID(), session = UUID()
        func owner(profile: String = "fixture", context: Int = 1,
                   epoch: UUID? = nil, createdAtMs: Int64 = 1) -> WordGameMountedOwner {
            .init(settingsID: ObjectIdentifier(tokens[0]), profileID: profile, createdAtMs: createdAtMs, kind: .adult,
                activation: epoch ?? activation, contextID: ObjectIdentifier(tokens[context]),
                containerID: ObjectIdentifier(tokens[2]))
        }
        let original = owner()
        func origin(_ owner: WordGameMountedOwner) -> WordGameLaunchOrigin {
            .init(owner: owner, practiceSessionID: session, mode: .tjEn)
        }
        var waiting = TodayDashboardMountAdmission.uninitialized
        waiting.begin(witness: original)
        waiting.observe(witness: original, origin: nil)
        XCTAssertEqual(waiting.pendingOwner, original)
        XCTAssertNil(waiting.admittedOwner)
        waiting.observe(witness: original, origin: origin(original))
        XCTAssertEqual(waiting.admittedOwner, original)
        for replacement in [owner(profile: "other"), owner(context: 3), owner(epoch: UUID()), owner(createdAtMs: 2)] {
            var invalid = TodayDashboardMountAdmission.uninitialized
            invalid.begin(witness: original)
            invalid.observe(witness: replacement, origin: nil)
            invalid.observe(witness: original, origin: origin(original))
            XCTAssertEqual(invalid, .retired)
            var mismatched = TodayDashboardMountAdmission.uninitialized
            mismatched.begin(witness: original)
            mismatched.observe(witness: original, origin: origin(replacement))
            XCTAssertEqual(mismatched, .retired)
        }
        var absent = TodayDashboardMountAdmission.uninitialized
        absent.begin(witness: nil)
        absent.begin(witness: original)
        absent.observe(witness: original, origin: origin(original))
        XCTAssertEqual(absent, .retired)
    }

    func testHomeStartNamesActualLevelTestOrVocabularyWithNoKnownPoolRequired() {
        for mode in DictionaryMode.allCases {
            let available = TodayHomeStartPlan.resolve(mode: mode, hasPlacement: false,
                placementAvailable: true, hasCompletedRound: false)
            XCTAssertEqual(available, mode.supportsEnglishPractice ? .levelTest : .vocabulary(starter: true))
            XCTAssertEqual(available.activityKey, mode.supportsEnglishPractice ? "Level Test" : "Vocabulary")
            XCTAssertEqual(TodayHomeStartPlan.resolve(mode: mode, hasPlacement: false,
                placementAvailable: false, hasCompletedRound: false), .vocabulary(starter: true))
            XCTAssertEqual(TodayHomeStartPlan.resolve(mode: mode, hasPlacement: true,
                placementAvailable: true, hasCompletedRound: false), .vocabulary(starter: true))
            XCTAssertEqual(TodayHomeStartPlan.resolve(mode: mode, hasPlacement: false,
                placementAvailable: true, hasCompletedRound: true), .vocabulary(starter: false))
        }
        XCTAssertEqual(TodayHomeStartPlan.vocabularyRoundSize, 5)
    }

    @MainActor
    func testHomeVocabularyUsesRealBundledStarterAndFreshStoreGradeForEveryMode() async throws {
        let repo = try DictionaryRepository(databaseURL: PortableXCTestResources.app("dictionary", ext: "sqlite"))
        for mode in DictionaryMode.allCases {
            // Exact WordGameView smartMix fresh-store path, without saved/known
            // words, placement offset, account, external requests or fake items.
            let pool = try await repo.learningCandidates(topic: nil, mode: mode,
                startOffset: 0, excludingIds: [], preferCloze: true, limit: 100)
            let selected = WordGameEngine.buildRoundQueue(candidates: pool, progressById: [:], now: .now,
                roundSize: TodayHomeStartPlan.vocabularyRoundSize, targetMaxFrequency: nil,
                preferStarterCloze: true, preferClozeCards: true)
            XCTAssertEqual(selected.count, 5, mode.rawValue)
            let items = WordGameEngine.makeRoundItems(selected: selected, allPool: pool,
                fallbackDistractors: pool.map { WordGameEngine.primaryTargetWord($0.preview) }.filter { !$0.isEmpty },
                progressById: [:], studyMode: mode)
            XCTAssertEqual(items.count, 5, mode.rawValue)
            let first = try XCTUnwrap(items.first)
            XCTAssertFalse(first.targetAnswer.isEmpty)
            let requirement = try XCTUnwrap(WordGamePriorityStoragePolicy.requirements(source: .smartMix,
                priorityIDs: [], readerBatch: nil, mode: mode, repositoryID: ObjectIdentifier(repo), card: first.card))
            XCTAssertFalse(requirement.existing)
            XCTAssertFalse(requirement.favorite)
            let container = try ModelContainer(for: FavoriteItem.self, FlashcardProgress.self,
                DailyStudyLog.self, ErrorEventRecord.self, CoinTransactionRecord.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let request = WordGameGradeRequest(card: first.card, isCorrect: true, usedHintOrNearMiss: false,
                responseMs: 1500, wasRetriedInRound: false, skill: .recognition, confidence: nil,
                isCollocation: false, isFormPrompt: false, ratingOverride: nil,
                sessionID:"home-starter-\(mode.rawValue)", actualText: first.targetAnswer,
                requireExistingCard: requirement.existing, requireMatchingFavorite: requirement.favorite, now: .now)
            XCTAssertThrowsError(try WordGameOwnedWriter.grade(request, container: container, authorize: { false }))
            XCTAssertTrue(try ModelContext(container).fetch(FetchDescriptor<FlashcardProgress>()).isEmpty)
            let ack = try WordGameOwnedWriter.grade(request, container: container, authorize: { true })
            XCTAssertTrue(ack.independentCorrect)
            let rows = try ModelContext(container).fetch(FetchDescriptor<FlashcardProgress>())
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.entryId, first.card.entryId)
        }
    }

    func testRawKnownAndPausedNeverManufactureLearnedCounts() {
        let now = Date(timeIntervalSince1970: 10_000), past = now.addingTimeInterval(-10)
        func row(_ id: Int64, state: String = "LEARNING", marked: Bool = false,
                 suspended: Bool = false, stage: Int = 0, reps: Int = 0, date: Date? = nil) -> HonestLearnerWordRow {
            TodayRecordedWordState.row(entryID: id, language: "en", headword: "fixture",
                suspended: suspended, markedKnown: marked, rawState: state,
                masteryStage: stage, repetitions: reps, reviewedAt: date, now: now)
        }
        let rawKnown = row(1, state: VocabState.known.rawValue, stage: 4, reps: 4, date: past)
        let explicitKnown = row(2, marked: true, stage: 4, reps: 4, date: past)
        let paused = row(3, state: VocabState.suspended.rawValue, stage: 4, reps: 4, date: past)
        let pausedKnown = row(4, state: VocabState.known.rawValue, suspended: true, stage: 4, reps: 4, date: past)
        let actualMastered = row(5, stage: 4, reps: 4, date: past)
        let actualLearned = row(6, stage: 1, reps: 1, date: past)
        let future = row(7, stage: 4, reps: 4, date: now.addingTimeInterval(1))
        let unreviewed = row(8, stage: 4, reps: 4)
        let malformedStage = row(9, stage: 5, date: past)
        XCTAssertTrue(rawKnown.isKnownSkipped)
        let noncanonical = row(10, state: "\u{212A}NOWN")
        XCTAssertFalse(noncanonical.isKnownSkipped)
        XCTAssertTrue(paused.isSuspended)
        XCTAssertTrue(pausedKnown.isSuspended)
        XCTAssertNil(future.lastReviewedAt)
        XCTAssertNil(unreviewed.lastReviewedAt)
        XCTAssertEqual(malformedStage.masteryStage, 0)
        let counts = ZeroWillpowerEngine.honestLearnerCounts(rows: [
            rawKnown, explicitKnown, paused, pausedKnown, actualMastered, actualLearned,
            future, unreviewed, malformedStage, row(1, stage: 4, reps: 4, date: past)
        ])
        XCTAssertEqual(counts.known, 2)
        XCTAssertEqual(counts.mastered, 1)
        XCTAssertEqual(counts.appLearned, 2)
    }
    @MainActor
    func testRecentErrorProjectionPreservesExactRollingWindowAcrossClockChanges() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let cutoff = now.addingTimeInterval(-14 * FsrsScheduler.daySeconds)
        func record(_ category: String, _ date: Date) -> ErrorEventRecord {
            ErrorEventRecord(category: category, source: "fixture", itemId: "test",
                sessionId: "fixture-round", expectedText: "fixture", actualText: "fixture", createdAt: date)
        }
        let older = (0..<600).map { _ in record("grammar:old", cutoff.addingTimeInterval(-1)) }
        let recent = [record("grammar:topic", cutoff), record("grammar:topic", cutoff.addingTimeInterval(1)),
                      record("grammar:topic", now), record("grammar:topic", now.addingTimeInterval(1)),
                      record(" ", now)]
        let rows = older + recent
        let all = rows.map { ZeroWillpowerEngine.ErrorEventSnapshot(category: $0.category, source: $0.source,
                    itemId: $0.itemId, createdAt: $0.createdAt) }
        let projected = TodayRecentErrorProjection.snapshots(rows, now: now)
        XCTAssertEqual(projected.count, recent.count)
        XCTAssertEqual(projected.first?.createdAt, cutoff)
        // Exact existing algorithm, including future timestamps and threshold.
        let expected = ZeroWillpowerEngine.detectRecurringErrorPatterns(events: all, now: now)
        XCTAssertEqual(TodayRecentErrorProjection.patterns(rows, now: now), expected)
        XCTAssertEqual(expected.first?.count, 4)
        for changed in [now.addingTimeInterval(-2), now.addingTimeInterval(2), now.addingTimeInterval(30 * FsrsScheduler.daySeconds)] {
            XCTAssertEqual(TodayRecentErrorProjection.patterns(rows, now: changed),
                ZeroWillpowerEngine.detectRecurringErrorPatterns(events: all, now: changed))
        }
        XCTAssertEqual(rows.count, 605)
    }

    @MainActor
    func testPersonalRowsRequireExactLiveMountedModelContext() throws {
        let store = try ModelContainer(for: FlashcardProgress.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let mounted = ModelContext(store)
        let replacement = ModelContext(store)
        let original = FlashcardProgress(entryId: 501, lang: "en",
            headword: "synthetic fixture", preview: "stored")
        let foreign = FlashcardProgress(entryId: 502, lang: "en",
            headword: "other synthetic fixture", preview: "stored")
        mounted.insert(original)
        replacement.insert(foreign)
        XCTAssertTrue(TodayQueryRowsAdmission.allCurrent([FlashcardProgress](), context: mounted))
        XCTAssertTrue(TodayQueryRowsAdmission.allCurrent([original], context: mounted))
        XCTAssertFalse(TodayQueryRowsAdmission.allCurrent([original], context: replacement))
        XCTAssertFalse(TodayQueryRowsAdmission.allCurrent([original, foreign], context: mounted))
        mounted.delete(original)
        XCTAssertFalse(TodayQueryRowsAdmission.allCurrent([original], context: mounted))
    }

    func testAutoCaptureRetainsValidRankingThresholdLimitAndExistingExclusion() {
        let history: [(entryId: Int64, lookupCount: Int)] =
            (1...12).map { (Int64($0), $0) }
        let excluded: Set<Int64> = [12]
        XCTAssertEqual(TodayAutoCaptureProjection.candidateIds(history: history,
            existingFlashcardIds: excluded, autoLearnAll: false), (2...11).reversed().map { Int64($0) })
        XCTAssertEqual(TodayAutoCaptureProjection.candidateIds(history: [(4, 1), (8, 2)],
            existingFlashcardIds: [], autoLearnAll: false), [8])
        XCTAssertEqual(TodayAutoCaptureProjection.candidateIds(history: [(4, 1), (8, 2)],
            existingFlashcardIds: [], autoLearnAll: true), [8, 4])
        XCTAssertEqual(TodayAutoCaptureProjection.candidateIds(history: [], existingFlashcardIds: [],
            autoLearnAll: true), [])
    }

    func testAutoCaptureDuplicateAndInvalidIdsSuppressOnlySuggestions() {
        let valid: [(entryId: Int64, lookupCount: Int)] = [(4, 7), (8, 3)]
        let invalidRows: [(entryId: Int64, lookupCount: Int)] = [(4, 7), (4, 1), (0, 7), (.min, 7)]
        for invalid in invalidRows {
            for autoLearnAll in [false, true] {
                XCTAssertEqual(TodayAutoCaptureProjection.candidateIds(history: valid + [invalid],
                    existingFlashcardIds: [], autoLearnAll: autoLearnAll), [])
            }
        }
        XCTAssertEqual(TodayAutoCaptureProjection.candidateIds(history: valid,
            existingFlashcardIds: [], autoLearnAll: false), [4, 8])
    }
}
