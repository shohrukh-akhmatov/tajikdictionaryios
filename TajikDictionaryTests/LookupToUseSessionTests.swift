import Foundation
import XCTest
@testable import TajikDictionary

private final class InMemoryLookupToUsePersistence: LookupToUsePersistencePort {
    private var firstAttempts: [String: LookupToUseAttemptRecord] = [:]
    private var schedules: [String: LookupToUseDay7Schedule] = [:]
    private var day7Attempts: [String: LookupToUseAttemptRecord] = [:]

    var forcedFirstAttemptAck: LookupToUsePersistAck?
    var forcedDay7Ack: LookupToUsePersistAck?
    var afterFirstWrite: (() -> Void)?
    var firstPersistCallCount = 0
    var day7PersistCallCount = 0

    private func storageKey(_ owner: LookupToUseOwnerScope, _ key: LookupToUseLessonKey) -> String {
        "\(owner.ownerID)|\(owner.storeIncarnation)|\(key.direction)|\(key.sense)|\(key.lessonVersion)|\(key.phraseID)"
    }

    func loadFirstAttempt(owner: LookupToUseOwnerScope, lessonKey: LookupToUseLessonKey) -> LookupToUseAttemptRecord? {
        firstAttempts[storageKey(owner, lessonKey)]
    }

    func loadDay7Schedule(owner: LookupToUseOwnerScope, lessonKey: LookupToUseLessonKey) -> LookupToUseDay7Schedule? {
        schedules[storageKey(owner, lessonKey)]
    }

    func loadDay7TransferAttempt(owner: LookupToUseOwnerScope, lessonKey: LookupToUseLessonKey) -> LookupToUseAttemptRecord? {
        day7Attempts[storageKey(owner, lessonKey)]
    }

    func persistFirstAttempt(
        _ record: LookupToUseAttemptRecord,
        day7Schedule: LookupToUseDay7Schedule
    ) -> LookupToUsePersistAck {
        firstPersistCallCount += 1
        if let forced = forcedFirstAttemptAck {
            return forced
        }
        let key = storageKey(record.scope, record.lessonKey)
        if let existing = firstAttempts[key] {
            return .alreadyRecorded(existing)
        }
        firstAttempts[key] = record
        schedules[key] = day7Schedule
        afterFirstWrite?()
        return .confirmed
    }

    func persistDay7TransferAttempt(_ record: LookupToUseAttemptRecord) -> LookupToUsePersistAck {
        day7PersistCallCount += 1
        if let forced = forcedDay7Ack {
            return forced
        }
        let key = storageKey(record.scope, record.lessonKey)
        if let existing = day7Attempts[key] {
            return .alreadyRecorded(existing)
        }
        day7Attempts[key] = record
        return .confirmed
    }
}

@MainActor
final class LookupToUseSessionTests: XCTestCase {
    private let validSHA = String(repeating: "a", count: 64)
    private let sampleKey = LookupToUseLessonKey(
        direction: "tg-en",
        sense: "greet-1",
        lessonVersion: "v1",
        phraseID: "lu-01"
    )

    private func makeManifest(
        active: Bool = true,
        state: String = "approved",
        releaseAuthority: Bool = true,
        day7DelayDays: Int = 7,
        day7PreAttemptHints: Bool = false,
        draftSHA256: String? = nil
    ) -> LookupToUseManifest {
        LookupToUseManifest(
            active: active,
            state: state,
            releaseAuthority: releaseAuthority,
            key: sampleKey,
            day7DelayDays: day7DelayDays,
            day7PreAttemptHints: day7PreAttemptHints,
            draftSHA256: draftSHA256 ?? validSHA
        )
    }

    private func makeContent(key: LookupToUseLessonKey? = nil) -> LookupToUseLessonContent {
        LookupToUseLessonContent(
            key: key ?? sampleKey,
            prompt: "Ask politely how someone is.",
            hintText: "Starts with 'Ahvol...'",
            acceptedVariants: ["ahvolaton chi tur ast", "ahvolaton chitur ast"],
            modelAnswer: "Ahvolaton chi tur ast?",
            conciseCorrectFeedback: "Good natural phrasing.",
            conciseRetryFeedback: "Saved. Review the model phrasing below."
        )
    }

    func testProductionLoaderRejectsEditorialHoldViolations() {
        XCTAssertEqual(
            LookupToUseLoader.admitForProduction(makeManifest(active: false)),
            .failure(.inactive)
        )
        XCTAssertEqual(
            LookupToUseLoader.admitForProduction(makeManifest(state: "private_candidate")),
            .failure(.unapprovedState("private_candidate"))
        )
        XCTAssertEqual(
            LookupToUseLoader.admitForProduction(makeManifest(state: "APPROVED")),
            .failure(.unapprovedState("APPROVED"))
        )
        XCTAssertEqual(
            LookupToUseLoader.admitForProduction(makeManifest(releaseAuthority: false)),
            .failure(.missingReleaseAuthority)
        )
        XCTAssertEqual(
            LookupToUseLoader.admitForProduction(makeManifest(day7DelayDays: 6)),
            .failure(.invalidDay7Delay(6))
        )
        XCTAssertEqual(
            LookupToUseLoader.admitForProduction(makeManifest(day7PreAttemptHints: true)),
            .failure(.day7PreAttemptHintsEnabled)
        )
        XCTAssertEqual(
            LookupToUseLoader.admitForProduction(makeManifest(draftSHA256: "short")),
            .failure(.invalidDraftSHA256)
        )

        let approved = LookupToUseLoader.admitForProduction(makeManifest(), content: makeContent())
        switch approved {
        case .success(let lesson):
            XCTAssertFalse(lesson.isPreview)
        case .failure(let error):
            XCTFail("Expected approved manifest admission, got \(error)")
        }
    }

    func testPreviewSeamAlwaysSetsPreviewBadgeFlag() throws {
        let privateManifest = makeManifest(active: false, state: "private_candidate", releaseAuthority: false)
        let previewManifest = LookupToUseLoader.admitForPreview(privateManifest)
        XCTAssertTrue(previewManifest.isPreview)

        let admitted = try LookupToUseLoader.admitForPreview(privateManifest, content: makeContent()).get()
        XCTAssertTrue(admitted.isPreview)
    }

    func testOwnerAndIncarnationGateBlocksUnconfirmedAndABAReplacement() throws {
        let lesson = try LookupToUseLoader.admitForPreview(
            makeManifest(active: false, state: "private_candidate", releaseAuthority: false),
            content: makeContent()
        ).get()
        let store = InMemoryLookupToUsePersistence()
        var currentOwner: LookupToUseOwnerScope? = LookupToUseOwnerScope(ownerID: "profile-a", storeIncarnation: "inc-1")
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

        let unconfirmedReceipt = LookupToUseSaveReceipt(
            ownerID: "profile-a",
            storeIncarnation: "inc-1",
            lessonKey: sampleKey,
            confirmed: false,
            confirmedAt: baseDate
        )
        let blockedUnconfirmed = LookupToUseSessionController(
            lesson: lesson,
            receipt: unconfirmedReceipt,
            persistence: store,
            currentOwnerProvider: { currentOwner },
            nowProvider: { baseDate }
        )
        XCTAssertFalse(blockedUnconfirmed.canOpenCurrentCard)
        XCTAssertFalse(blockedUnconfirmed.start())
        if case .blocked = blockedUnconfirmed.phase {} else {
            XCTFail("Expected blocked phase for unconfirmed receipt")
        }

        let validReceipt = LookupToUseSaveReceipt(
            ownerID: "profile-a",
            storeIncarnation: "inc-1",
            lessonKey: sampleKey,
            confirmed: true,
            confirmedAt: baseDate
        )
        let controller = LookupToUseSessionController(
            lesson: lesson,
            receipt: validReceipt,
            persistence: store,
            currentOwnerProvider: { currentOwner },
            nowProvider: { baseDate }
        )
        XCTAssertTrue(controller.canOpenCurrentCard)
        XCTAssertTrue(controller.start())

        // Simulate A -> B -> A profile replacement with new store incarnation.
        currentOwner = LookupToUseOwnerScope(ownerID: "profile-b", storeIncarnation: "inc-b")
        XCTAssertFalse(controller.canOpenCurrentCard)
        currentOwner = LookupToUseOwnerScope(ownerID: "profile-a", storeIncarnation: "inc-2")
        XCTAssertFalse(controller.canOpenCurrentCard)
        let ack = controller.submitAttempt("ahvolaton chi tur ast")
        if case .failed = ack {} else {
            XCTFail("Expected failed ack after A->B->A incarnation change")
        }
        XCTAssertEqual(store.firstPersistCallCount, 0)
        XCTAssertEqual(controller.firstAttemptCreditCount, 0)
    }

    func testByteDistinctCanonicallyEquivalentOwnerIDsNeverMatch() throws {
        let lesson = try LookupToUseLoader.admitForProduction(makeManifest(), content: makeContent()).get()
        let store = InMemoryLookupToUsePersistence()
        let composed = "caf\u{00E9}"
        let decomposed = "cafe\u{0301}"
        XCTAssertEqual(composed, decomposed)
        XCTAssertFalse(composed.utf8.elementsEqual(decomposed.utf8))

        let receipt = LookupToUseSaveReceipt(
            ownerID: composed,
            storeIncarnation: "inc-1",
            lessonKey: sampleKey,
            confirmed: true,
            confirmedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let controller = LookupToUseSessionController(
            lesson: lesson,
            receipt: receipt,
            persistence: store,
            currentOwnerProvider: { LookupToUseOwnerScope(ownerID: decomposed, storeIncarnation: "inc-1") }
        )
        XCTAssertFalse(controller.canOpenCurrentCard)
    }

    func testStartLaterSkipAndModelAnswerHiddenDuringFirstAttempt() throws {
        let lesson = try LookupToUseLoader.admitForProduction(makeManifest(), content: makeContent()).get()
        let store = InMemoryLookupToUsePersistence()
        let owner = LookupToUseOwnerScope(ownerID: "profile-a", storeIncarnation: "inc-1")
        let receipt = LookupToUseSaveReceipt(
            ownerID: owner.ownerID,
            storeIncarnation: owner.storeIncarnation,
            lessonKey: sampleKey,
            confirmed: true,
            confirmedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )

        let controller = LookupToUseSessionController(
            lesson: lesson,
            receipt: receipt,
            persistence: store,
            currentOwnerProvider: { owner }
        )
        XCTAssertEqual(controller.phase, .offered)
        XCTAssertFalse(controller.visibleDuringFirstAttempt)
        XCTAssertFalse(controller.isModelAnswerVisible)

        XCTAssertTrue(controller.deferLater())
        XCTAssertEqual(controller.phase, .deferredLater)

        XCTAssertTrue(controller.start())
        XCTAssertEqual(controller.phase, .activeFirstAttempt)
        XCTAssertFalse(controller.visibleDuringFirstAttempt)
        XCTAssertFalse(controller.isModelAnswerVisible)

        XCTAssertTrue(controller.skip())
        XCTAssertEqual(controller.phase, .skipped)
        XCTAssertFalse(controller.start())
    }

    func testImmutableFirstAttemptFailedAckNoDuplicateAndRestartRecovery() throws {
        let lesson = try LookupToUseLoader.admitForProduction(makeManifest(), content: makeContent()).get()
        let store = InMemoryLookupToUsePersistence()
        let owner = LookupToUseOwnerScope(ownerID: "profile-a", storeIncarnation: "inc-1")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let receipt = LookupToUseSaveReceipt(
            ownerID: owner.ownerID,
            storeIncarnation: owner.storeIncarnation,
            lessonKey: sampleKey,
            confirmed: true,
            confirmedAt: t0
        )

        let controller = LookupToUseSessionController(
            lesson: lesson,
            receipt: receipt,
            persistence: store,
            currentOwnerProvider: { owner },
            nowProvider: { t0 }
        )
        XCTAssertTrue(controller.start())

        // Failed / unconfirmed ACK must not credit or lock in first attempt.
        store.forcedFirstAttemptAck = .failed("disk_full")
        XCTAssertEqual(controller.submitAttempt("wrong first try"), .failed("disk_full"))
        XCTAssertEqual(controller.firstAttemptCreditCount, 0)
        XCTAssertNil(controller.firstAttemptRecord)
        if case .persistUnconfirmed = controller.phase {} else {
            XCTFail("Expected persistUnconfirmed after failed ACK")
        }

        // Unconfirmed ACK also grants zero credit.
        store.forcedFirstAttemptAck = .unconfirmed
        XCTAssertEqual(controller.submitAttempt("wrong first try"), .unconfirmed)
        XCTAssertEqual(controller.firstAttemptCreditCount, 0)

        // Confirmed write persists exactly once and reveals model answer afterwards.
        store.forcedFirstAttemptAck = nil
        XCTAssertTrue(controller.start()) // Same retry action as the Today card.
        XCTAssertNotNil(controller.revealHint())
        XCTAssertEqual(controller.submitAttempt("ahvolaton chi tur ast"), .confirmed)
        XCTAssertEqual(controller.firstAttemptCreditCount, 1)
        XCTAssertTrue(controller.isModelAnswerVisible)
        let recorded = try XCTUnwrap(controller.firstAttemptRecord)
        XCTAssertFalse(recorded.isDay7Transfer)
        XCTAssertTrue(recorded.hintsShownBeforeAttempt)
        XCTAssertEqual(recorded.matchedVariant, "ahvolaton chi tur ast")

        // Repeated submit must never overwrite or duplicate credit.
        let repeatAck = controller.submitAttempt("different overwrite attempt")
        if case .alreadyRecorded(let existing) = repeatAck {
            XCTAssertEqual(existing, recorded)
        } else {
            XCTFail("Expected alreadyRecorded on repeat submit")
        }
        XCTAssertEqual(controller.firstAttemptCreditCount, 1)

        // Restarting controller loads durable record without duplicating credit.
        let restarted = LookupToUseSessionController(
            lesson: lesson,
            receipt: receipt,
            persistence: store,
            currentOwnerProvider: { owner },
            nowProvider: { t0.addingTimeInterval(3_600) }
        )
        XCTAssertEqual(restarted.firstAttemptRecord, recorded)
        XCTAssertEqual(restarted.firstAttemptCreditCount, 0)
    }

    func testDay7UnaidedTransferScheduledAndTrackedDistinctlyFromFirstAttempt() throws {
        let lesson = try LookupToUseLoader.admitForProduction(makeManifest(), content: makeContent()).get()
        let store = InMemoryLookupToUsePersistence()
        let owner = LookupToUseOwnerScope(ownerID: "profile-a", storeIncarnation: "inc-1")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var now = t0
        let receipt = LookupToUseSaveReceipt(
            ownerID: owner.ownerID,
            storeIncarnation: owner.storeIncarnation,
            lessonKey: sampleKey,
            confirmed: true,
            confirmedAt: t0
        )

        let controller = LookupToUseSessionController(
            lesson: lesson,
            receipt: receipt,
            persistence: store,
            currentOwnerProvider: { owner },
            nowProvider: { now }
        )
        XCTAssertTrue(controller.start())
        _ = controller.revealHint()
        XCTAssertEqual(controller.submitAttempt("ahvolaton chi tur ast"), .confirmed)

        let schedule = try XCTUnwrap(controller.day7Schedule)
        XCTAssertEqual(schedule.dueAt, t0.addingTimeInterval(7 * 86_400))
        XCTAssertFalse(schedule.preAttemptHints)

        // Before Day 7: still awaitingDay7, hints unavailable.
        now = t0.addingTimeInterval(7 * 86_400 - 1)
        controller.refresh()
        if case .awaitingDay7 = controller.phase {} else {
            XCTFail("Expected awaitingDay7 before 7 days elapsed")
        }

        // At Day 7: opens Day 7 no-hint transfer, model answer and hints hidden.
        now = t0.addingTimeInterval(7 * 86_400)
        controller.refresh()
        if case .activeDay7Transfer = controller.phase {} else {
            XCTFail("Expected activeDay7Transfer at Day 7")
        }
        XCTAssertFalse(controller.isModelAnswerVisible)
        XCTAssertFalse(controller.canRevealHint)
        XCTAssertNil(controller.revealHint())

        XCTAssertEqual(controller.submitAttempt("ahvolaton chitur ast"), .confirmed)
        XCTAssertEqual(controller.firstAttemptCreditCount, 1)
        XCTAssertEqual(controller.day7TransferCreditCount, 1)

        let first = try XCTUnwrap(controller.firstAttemptRecord)
        let day7 = try XCTUnwrap(controller.day7TransferRecord)
        XCTAssertFalse(first.isDay7Transfer)
        XCTAssertTrue(first.hintsShownBeforeAttempt)
        XCTAssertTrue(day7.isDay7Transfer)
        XCTAssertFalse(day7.hintsShownBeforeAttempt)
        XCTAssertNotEqual(first.submittedAt, day7.submittedAt)
    }

    func testDurableFirstAndTransferRecordsSurviveReopenAndCorruptionCannotOverwrite() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let lesson = try LookupToUseLoader.admitForProduction(makeManifest(), content: makeContent()).get()
        let owner = LookupToUseOwnerScope(ownerID: "a", storeIncarnation: "1")
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let receipt = LookupToUseSaveReceipt(ownerID: "a", storeIncarnation: "1", lessonKey: sampleKey,
                                             confirmed: true, confirmedAt: now)
        func reopen() -> LookupToUseSessionController {
            LookupToUseSessionController(lesson: lesson, receipt: receipt,
                persistence: LookupToUseAttemptStore(directory: folder), currentOwnerProvider: { owner }, nowProvider: { now })
        }
        let first = reopen()
        XCTAssertTrue(first.start())
        XCTAssertNotNil(first.revealHint())
        XCTAssertTrue(first.deferLater())
        XCTAssertTrue(first.start())
        XCTAssertEqual(first.submitAttempt("original"), .confirmed)
        XCTAssertTrue(try XCTUnwrap(reopen().firstAttemptRecord).hintsShownBeforeAttempt)
        now.addTimeInterval(7 * 86_400)
        let transfer = reopen()
        XCTAssertFalse(transfer.canRevealHint)
        XCTAssertEqual(transfer.submitAttempt("transfer"), .confirmed)
        XCTAssertEqual(reopen().day7TransferRecord?.responseText, "transfer")
        XCTAssertEqual(reopen().firstAttemptRecord?.responseText, "original")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let file = try XCTUnwrap(files.first { $0.pathExtension == "first" })
        let corrupt = Data([0xff])
        try corrupt.write(to: file)
        let retry = reopen()
        _ = retry.start()
        XCTAssertEqual(retry.submitAttempt("replacement"), .unconfirmed)
        XCTAssertEqual(try Data(contentsOf: file), corrupt)
        XCTAssertFalse(retry.isModelAnswerVisible)
    }

    func testNoCreditOrFeedbackIfOwnerChangesDuringSave() throws {
        let lesson = try LookupToUseLoader.admitForProduction(makeManifest(), content: makeContent()).get()
        let store = InMemoryLookupToUsePersistence()
        var owner: LookupToUseOwnerScope? = .init(ownerID: "a", storeIncarnation: "1")
        let receipt = LookupToUseSaveReceipt(ownerID: "a", storeIncarnation: "1", lessonKey: sampleKey,
                                             confirmed: true, confirmedAt: .now)
        let controller = LookupToUseSessionController(lesson: lesson, receipt: receipt,
            persistence: store, currentOwnerProvider: { owner })
        store.afterFirstWrite = { owner = nil }
        XCTAssertTrue(controller.start())
        XCTAssertEqual(controller.submitAttempt("original"), .unconfirmed)
        XCTAssertEqual(controller.firstAttemptCreditCount, 0)
        XCTAssertNil(controller.firstAttemptRecord)
        XCTAssertNil(controller.lastFeedback)
        XCTAssertFalse(controller.isModelAnswerVisible)
    }
}
