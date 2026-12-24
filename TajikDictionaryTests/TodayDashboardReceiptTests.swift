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
}
