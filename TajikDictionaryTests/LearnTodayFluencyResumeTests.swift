import Foundation
import XCTest
@testable import TajikDictionary

// AUTHORED / UNRUN (Windows source-only session; run on macOS Xcode test target)
final class LearnTodayFluencyResumeTests: XCTestCase {
    func testDueCapEnforcesMaximumOf50AndComebackCapOf7() {
        XCTAssertEqual(ZeroWillpowerEngine.maxVisibleDueCap, 50)
        XCTAssertEqual(ZeroWillpowerEngine.cappedDueCount(rawDueCount: 120, dailyGoal: 100, isComebackMode: false), 50)
        XCTAssertEqual(ZeroWillpowerEngine.cappedDueCount(rawDueCount: 120, dailyGoal: 30, isComebackMode: false), 30)
        XCTAssertEqual(ZeroWillpowerEngine.cappedDueCount(rawDueCount: 12, dailyGoal: 50, isComebackMode: false), 12)
        XCTAssertEqual(ZeroWillpowerEngine.cappedDueCount(rawDueCount: 120, dailyGoal: 50, isComebackMode: true), 7)
        XCTAssertEqual(ZeroWillpowerEngine.cappedDueCount(rawDueCount: -5, dailyGoal: 50, isComebackMode: false), 0)
    }

    func testPost50RestCueTriggersAtExactly50ReviewedToday() {
        XCTAssertFalse(ZeroWillpowerEngine.shouldShowPost50RestCue(todayReviewed: 0))
        XCTAssertFalse(ZeroWillpowerEngine.shouldShowPost50RestCue(todayReviewed: 49))
        XCTAssertTrue(ZeroWillpowerEngine.shouldShowPost50RestCue(todayReviewed: 50))
        XCTAssertTrue(ZeroWillpowerEngine.shouldShowPost50RestCue(todayReviewed: 75))

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let todayKey = WordGameEngine.dateKey(for: now)
        let logs = [
            DailyStudySnapshot(dateKey: todayKey, wordsReviewed: 50, wordsLearned: 0, xpEarned: 0, roundsCompleted: 2)
        ]
        XCTAssertEqual(ZeroWillpowerEngine.todayReviewedCount(logs: logs, now: now), 50)
        XCTAssertTrue(ZeroWillpowerEngine.shouldShowPost50RestCue(todayReviewed: ZeroWillpowerEngine.todayReviewedCount(logs: logs, now: now)))
    }

    func testHonestCountsDeduplicateExcludeInvalidAndSuspendedAndSeparateKnownMasteredAppLearned() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let rows: [HonestLearnerWordRow] = [
            // Invalid rows excluded.
            .init(entryId: 0, lang: "tg", headword: "китоб", isSuspended: false, isKnownSkipped: true, masteryStage: 5, repetitions: 3, lastReviewedAt: now),
            .init(entryId: 1, lang: "xx", headword: "китоб", isSuspended: false, isKnownSkipped: true, masteryStage: 5, repetitions: 3, lastReviewedAt: now),
            .init(entryId: 2, lang: "tg", headword: "   ", isSuspended: false, isKnownSkipped: false, masteryStage: 4, repetitions: 2, lastReviewedAt: now),
            // Suspended excluded.
            .init(entryId: 3, lang: "tg", headword: "хона", isSuspended: true, isKnownSkipped: false, masteryStage: 5, repetitions: 5, lastReviewedAt: now),
            // Entry 10 duplicated: known flag takes precedence over mastered/app-learned.
            .init(entryId: 10, lang: "tg", headword: "об", isSuspended: false, isKnownSkipped: false, masteryStage: 4, repetitions: 4, lastReviewedAt: now),
            .init(entryId: 10, lang: "tg", headword: "об", isSuspended: false, isKnownSkipped: true, masteryStage: 0, repetitions: 0, lastReviewedAt: nil),
            // Entry 11: mastered & app-learned (single count).
            .init(entryId: 11, lang: "tg", headword: "нон", isSuspended: false, isKnownSkipped: false, masteryStage: 4, repetitions: 3, lastReviewedAt: now),
            .init(entryId: 11, lang: "tg", headword: "нон", isSuspended: false, isKnownSkipped: false, masteryStage: 4, repetitions: 3, lastReviewedAt: now),
            // Entry 12: app-learned only (not mastered).
            .init(entryId: 12, lang: "tg", headword: "рӯз", isSuspended: false, isKnownSkipped: false, masteryStage: 1, repetitions: 1, lastReviewedAt: now),
            // Entry 13: never reviewed (neither mastered nor app-learned).
            .init(entryId: 13, lang: "tg", headword: "шаб", isSuspended: false, isKnownSkipped: false, masteryStage: 0, repetitions: 0, lastReviewedAt: nil),
        ]

        let counts = ZeroWillpowerEngine.honestLearnerCounts(rows: rows)
        XCTAssertEqual(counts.known, 1)
        XCTAssertEqual(counts.mastered, 1)
        XCTAssertEqual(counts.appLearned, 2)
    }

    func testHonestWeeklyDenominatorIsBoundedBetweenOneAndSeven() {
        XCTAssertEqual(ZeroWillpowerEngine.honestWeeklyDenominator(goalDays: 0), 1)
        XCTAssertEqual(ZeroWillpowerEngine.honestWeeklyDenominator(goalDays: -3), 1)
        XCTAssertEqual(ZeroWillpowerEngine.honestWeeklyDenominator(goalDays: 3), 3)
        XCTAssertEqual(ZeroWillpowerEngine.honestWeeklyDenominator(goalDays: 7), 7)
        XCTAssertEqual(ZeroWillpowerEngine.honestWeeklyDenominator(goalDays: 14), 7)
    }

    func testFluencyCheckpointShowsContinueOnlyForExactOwnerAndIncarnation() throws {
        let updatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let checkpoint = FluencySprintCheckpoint(
            ownerID: "profile-a",
            storeIncarnation: "inc-1",
            stageIndex: 3,
            completedIDs: [101, 102, 103],
            updatedAt: updatedAt,
            isConfirmed: true
        )
        let data = try XCTUnwrap(checkpoint.encodedConfirmed())

        // Exact match -> Continue.
        let exact = FluencySprintLaunchAction.resolve(
            checkpointData: data,
            expectedOwnerID: "profile-a",
            expectedStoreIncarnation: "inc-1"
        )
        XCTAssertEqual(exact, .resume(checkpoint))
        XCTAssertEqual(exact.buttonTitleKey, "Continue")

        // Profile switch to B -> Start.
        let switchedToB = FluencySprintLaunchAction.resolve(
            checkpointData: data,
            expectedOwnerID: "profile-b",
            expectedStoreIncarnation: "inc-b"
        )
        XCTAssertEqual(switchedToB, .start)
        XCTAssertEqual(switchedToB.buttonTitleKey, "Start")

        // A -> B -> A with new store incarnation -> Start.
        let replacedIncarnation = FluencySprintLaunchAction.resolve(
            checkpointData: data,
            expectedOwnerID: "profile-a",
            expectedStoreIncarnation: "inc-2"
        )
        XCTAssertEqual(replacedIncarnation, .start)
        XCTAssertEqual(replacedIncarnation.buttonTitleKey, "Start")

        // Byte-distinct canonically equivalent owner ID -> Start.
        let composed = FluencySprintCheckpoint(
            ownerID: "caf\u{00E9}",
            storeIncarnation: "inc-1",
            stageIndex: 1,
            completedIDs: [10],
            updatedAt: updatedAt,
            isConfirmed: true
        )
        let composedData = try XCTUnwrap(composed.encodedConfirmed())
        XCTAssertEqual(
            FluencySprintLaunchAction.resolve(
                checkpointData: composedData,
                expectedOwnerID: "cafe\u{0301}",
                expectedStoreIncarnation: "inc-1"
            ),
            .start
        )
    }

    func testFluencyCheckpointRejectsCorruptUnconfirmedAndInvalidPayloads() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Nil, empty, and corrupt JSON -> Start.
        XCTAssertEqual(FluencySprintLaunchAction.resolve(checkpointData: nil, expectedOwnerID: "a", expectedStoreIncarnation: "i1"), .start)
        XCTAssertEqual(FluencySprintLaunchAction.resolve(checkpointData: Data(), expectedOwnerID: "a", expectedStoreIncarnation: "i1"), .start)
        XCTAssertEqual(FluencySprintLaunchAction.resolve(checkpointData: Data("{not json".utf8), expectedOwnerID: "a", expectedStoreIncarnation: "i1"), .start)

        // Unconfirmed checkpoint cannot encode or decode to Continue.
        let unconfirmed = FluencySprintCheckpoint(
            ownerID: "a", storeIncarnation: "i1", stageIndex: 1, completedIDs: [1], updatedAt: now, isConfirmed: false
        )
        XCTAssertNil(unconfirmed.encodedConfirmed())

        // Duplicate completed IDs and negative stageIndex rejected.
        let duplicateIDs = FluencySprintCheckpoint(
            ownerID: "a", storeIncarnation: "i1", stageIndex: 1, completedIDs: [7, 7], updatedAt: now, isConfirmed: true
        )
        XCTAssertFalse(duplicateIDs.isStructurallyValid)
        XCTAssertNil(duplicateIDs.encodedConfirmed())

        let negativeStage = FluencySprintCheckpoint(
            ownerID: "a", storeIncarnation: "i1", stageIndex: -1, completedIDs: [7], updatedAt: now, isConfirmed: true
        )
        XCTAssertFalse(negativeStage.isStructurallyValid)
        XCTAssertNil(negativeStage.encodedConfirmed())

        // Raw JSON bypass attempt with isConfirmed: false still rejected on decode.
        let rawUnconfirmed = Data(
            #"{"ownerID":"a","storeIncarnation":"i1","stageIndex":1,"completedIDs":[1],"updatedAt":1800000000,"isConfirmed":false}"#.utf8
        )
        XCTAssertEqual(
            FluencySprintLaunchAction.resolve(checkpointData: rawUnconfirmed, expectedOwnerID: "a", expectedStoreIncarnation: "i1"),
            .start
        )
    }
}
