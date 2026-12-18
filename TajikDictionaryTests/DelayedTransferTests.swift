import CryptoKit
import Foundation
import XCTest
@testable import TajikDictionary

final class DelayedTransferTests: XCTestCase {
    typealias Transfer = DelayedTransfer

    // Shared fixture constants matching d7_behavior.synthetic.json
    private let scope = Transfer.Scope(profileID: "synthetic-A", requestID: "request-01", revision: "r1")
    private let initialQualifyingAtMs: Int64 = 1_804_680_000_000 // 2027-03-10T12:00:00.000Z
    private let dueAtMs: Int64 = 1_805_284_800_000               // 2027-03-17T12:00:00.000Z
    private let originalPromptID = "training-A"
    private let transferPromptID = "unseen-B"
    private let unseenPromptText = "Synthetic unseen prompt"

    @MainActor
    private func withDefaults(_ test: (UserDefaults) throws -> Void) throws {
        let suite = "DelayedTransferTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try test(defaults)
    }

    private func parseISO8601Ms(_ value: String) throws -> Int64 {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = try XCTUnwrap(formatter.date(from: value))
        return Transfer.epochMs(for: date)
    }

    private func makeDomain(
        at: Int64? = nil,
        alternate: Transfer.Scope? = nil,
        context: String? = nil,
        prompt: String? = nil,
        approved: Bool = true
    ) -> Transfer? {
        Transfer.create(
            first: .init(
                scope: scope,
                attemptID: "attempt-01",
                originalContextID: originalPromptID,
                submittedAtMs: at ?? initialQualifyingAtMs
            ),
            probe: .init(
                scope: alternate ?? scope,
                unseenContextID: context ?? transferPromptID,
                prompt: prompt ?? unseenPromptText,
                sameSkillAndUnseenReviewed: approved
            )
        )
    }

    private func makeProbe(
        for targetScope: Transfer.Scope? = nil,
        contextID: String? = nil,
        prompt: String? = nil,
        approved: Bool = true
    ) -> Transfer.VettedProbe {
        Transfer.VettedProbe(
            scope: targetScope ?? scope,
            unseenContextID: contextID ?? transferPromptID,
            prompt: prompt ?? unseenPromptText,
            sameSkillAndUnseenReviewed: approved
        )
    }

    // MARK: - Domain Invariants (83c65b5 parity)

    // D7-01: reject invalid vetted-profile evidence; caller owns durable first selection.
    func testInvalidOrUnvettedEvidenceCannotCreateProbe() {
        XCTAssertNil(makeDomain(at: 0))
        XCTAssertNil(makeDomain(at: -100))
        XCTAssertNil(makeDomain(at: .max))
        XCTAssertNil(makeDomain(context: originalPromptID))
        XCTAssertNil(makeDomain(context: " "))
        XCTAssertNil(makeDomain(prompt: " "))
        XCTAssertNil(makeDomain(approved: false))
        XCTAssertNil(makeDomain(alternate: .init(profileID: "synthetic-A", requestID: "request-01", revision: "r2")))
    }

    // D7-02/03: domain-only elapsed boundary and transient clock rollback.
    func testBoundaryOverdueAndRollbackBeforeCommit() throws {
        let state = try XCTUnwrap(makeDomain())
        XCTAssertNil(state.prompt(currentScope: scope, nowMs: dueAtMs - 1))
        XCTAssertEqual(state.prompt(currentScope: scope, nowMs: dueAtMs), unseenPromptText)
        XCTAssertEqual(state.prompt(currentScope: scope, nowMs: dueAtMs + 86_400_000), unseenPromptText)
        XCTAssertNil(state.prompt(currentScope: scope, nowMs: dueAtMs - 1))
        XCTAssertNil(
            state.submit(currentScope: scope, nowMs: dueAtMs - 1, response: "early", wasUnaided: true)
                .committed(currentScope: scope)
        )
    }

    // D7-05: deny changed scope; return to identical scope does not alter pending evidence.
    func testScopeChangesDoNotRevealOrWrite() throws {
        let state = try XCTUnwrap(makeDomain())
        for wrong in [
            Transfer.Scope(profileID: "synthetic-B", requestID: "request-01", revision: "r1"),
            Transfer.Scope(profileID: "synthetic-A", requestID: "other", revision: "r1"),
            Transfer.Scope(profileID: "synthetic-A", requestID: "request-01", revision: "r2")
        ] {
            XCTAssertNil(state.prompt(currentScope: wrong, nowMs: dueAtMs))
            XCTAssertNil(
                state.submit(currentScope: wrong, nowMs: dueAtMs, response: "not allowed", wasUnaided: true)
                    .committed(currentScope: scope)
            )
            XCTAssertNil(
                state.submit(currentScope: scope, nowMs: dueAtMs, response: "accepted", wasUnaided: true)
                    .committed(currentScope: wrong)
            )
        }
    }

    // D7-04/06: prompt-only output; blank rejection, immutable independent commit, guided replay separation.
    func testFirstOriginalResponseIsImmutableThroughRetriesAndRollback() throws {
        let state = try XCTUnwrap(makeDomain())
        for invalid in ["  \n", "\u{0085}\u{00A0}", String(repeating: "😀", count: 1_001)] {
            XCTAssertNil(
                state.submit(currentScope: scope, nowMs: dueAtMs, response: invalid, wasUnaided: true)
                    .committed(currentScope: scope)
            )
        }
        XCTAssertNotNil(
            state.submit(currentScope: scope, nowMs: dueAtMs, response: "on time", wasUnaided: true)
                .committed(currentScope: scope)
        )

        let afterGuidedOnly = state.submit(currentScope: scope, nowMs: dueAtMs, response: "guided", wasUnaided: false)
        XCTAssertNil(afterGuidedOnly.committed(currentScope: scope))
        XCTAssertEqual(afterGuidedOnly.recordedGuidedReplays(currentScope: scope).count, 1)
        XCTAssertEqual(afterGuidedOnly.recordedGuidedReplays(currentScope: scope).first?.isIndependentEvidence, false)

        let committed = state.submit(
            currentScope: scope,
            nowMs: dueAtMs + 1,
            response: "\u{0085}\u{00A0}original  ",
            wasUnaided: true
        )
        XCTAssertNil(committed.prompt(currentScope: scope, nowMs: dueAtMs - 1))
        XCTAssertNil(committed.prompt(currentScope: scope, nowMs: dueAtMs + 2))
        let retry = committed.submit(currentScope: scope, nowMs: dueAtMs + 2, response: "replacement", wasUnaided: true)
        let evidence = try XCTUnwrap(retry.committed(currentScope: scope))
        XCTAssertEqual(evidence.originalResponse, "\u{0085}\u{00A0}original  ")
        XCTAssertEqual(evidence.scope, scope)
        XCTAssertEqual(evidence.firstAttemptID, "attempt-01")
        XCTAssertEqual(evidence.probeContextID, transferPromptID)
        XCTAssertEqual(evidence.submittedAtMs, dueAtMs + 1)
    }

    // MARK: - Fixture Acceptance Vectors (D7-01 .. D7-06) with Durable Store & Token Fencing

    // D7-01: Blank/nonqualifying -> no schedule; first qualifying -> schedule created; repeat -> immutable timestamp & due.
    @MainActor
    func testD701_QualifyingDeduplicatedScheduleCreation() throws {
        try withDefaults { defaults in
            let store = TodayLearningSlotStore(defaults: defaults) { self.scope.profileID }
            let firstScope = scope.firstResponseScope
            let initialDate = Date(timeIntervalSince1970: Double(initialQualifyingAtMs) / 1000.0)

            // 1. Nonqualifying / blank original -> no schedule created.
            XCTAssertEqual(
                store.commitFirstAttempt(text: "  \n\t\u{00A0}", scope: firstScope, now: initialDate),
                .rejected(.blankInput)
            )
            XCTAssertEqual(
                store.scheduleDelayedTransferFromSavedFirstAttempt(
                    for: firstScope,
                    originalContextID: originalPromptID,
                    probe: makeProbe()
                ),
                .rejected(.noSavedFirstAttempt)
            )
            XCTAssertEqual(store.loadDelayedTransfer(for: scope), .empty)

            // 2. First qualifying original -> schedule created with 7-day UTC due instant.
            XCTAssertEqual(
                store.commitFirstAttempt(text: "Ман китоб мехонам.", scope: firstScope, now: initialDate),
                .committed(TodayFirstAttempt(text: "Ман китоб мехонам.", submittedAt: initialDate))
            )
            let createdOutcome = store.scheduleDelayedTransferFromSavedFirstAttempt(
                for: firstScope,
                originalContextID: originalPromptID,
                attemptID: "attempt-initial",
                probe: makeProbe()
            )
            guard case .created(let created) = createdOutcome else {
                return XCTFail("Expected .created, got \(createdOutcome)")
            }
            XCTAssertEqual(created.first.submittedAtMs, initialQualifyingAtMs)
            XCTAssertEqual(created.dueAtMs, dueAtMs)
            XCTAssertEqual(created.first.attemptID, "attempt-initial")

            // 3. Repeat qualifying attempt -> deduplicated; retains first timestamp, attemptID, and dueAtMs.
            let repeatFirst = Transfer.VettedFirst(
                scope: scope,
                attemptID: "attempt-retry",
                originalContextID: originalPromptID,
                submittedAtMs: initialQualifyingAtMs + 86_400_000
            )
            let dedupedOutcome = store.scheduleDelayedTransfer(first: repeatFirst, probe: makeProbe())
            guard case .alreadyScheduled(let existing) = dedupedOutcome else {
                return XCTFail("Expected .alreadyScheduled, got \(dedupedOutcome)")
            }
            XCTAssertEqual(existing.first.submittedAtMs, initialQualifyingAtMs)
            XCTAssertEqual(existing.dueAtMs, dueAtMs)
            XCTAssertEqual(existing.first.attemptID, "attempt-initial")
        }
    }

    // D7-02: 1ms UTC boundary, unseen prompt only, +05:00 offset equivalence, +1 day overdue without penalty.
    @MainActor
    func testD702_ExactUTCBoundaryOffsetEquivalenceAndOverdueNoPenalty() throws {
        let initialMs = try parseISO8601Ms("2027-03-10T12:00:00.000Z")
        let beforeDueMs = try parseISO8601Ms("2027-03-17T11:59:59.999Z")
        let exactDueMs = try parseISO8601Ms("2027-03-17T12:00:00.000Z")
        let offsetSameInstantMs = try parseISO8601Ms("2027-03-17T17:00:00.000+05:00")
        let overdueMs = try parseISO8601Ms("2027-03-18T12:00:00.000Z")

        XCTAssertEqual(initialMs, initialQualifyingAtMs)
        XCTAssertEqual(beforeDueMs, dueAtMs - 1)
        XCTAssertEqual(exactDueMs, dueAtMs)
        XCTAssertEqual(offsetSameInstantMs, dueAtMs)
        XCTAssertEqual(overdueMs, dueAtMs + 86_400_000)

        let transfer = try XCTUnwrap(makeDomain(at: initialMs))
        XCTAssertNil(transfer.presentation(currentScope: scope, nowMs: beforeDueMs))

        let atDue = try XCTUnwrap(transfer.presentation(currentScope: scope, nowMs: exactDueMs))
        XCTAssertEqual(atDue.transferPromptID, transferPromptID)
        XCTAssertNotEqual(atDue.transferPromptID, originalPromptID)
        XCTAssertEqual(atDue.prompt, unseenPromptText)
        XCTAssertFalse(atDue.isOverdue)
        XCTAssertFalse(atDue.penaltyApplied)

        let atOffset = try XCTUnwrap(transfer.presentation(currentScope: scope, nowMs: offsetSameInstantMs))
        XCTAssertEqual(atOffset, atDue)

        let atOverdue = try XCTUnwrap(transfer.presentation(currentScope: scope, nowMs: overdueMs))
        XCTAssertEqual(atOverdue.transferPromptID, transferPromptID)
        XCTAssertEqual(atOverdue.prompt, unseenPromptText)
        XCTAssertTrue(atOverdue.isOverdue)
        XCTAssertFalse(atOverdue.penaltyApplied)
    }

    // D7-03: Offline restart durability and clock rollback before commit.
    @MainActor
    func testD703_RestartPersistenceAndClockRollbackBeforeCommit() throws {
        try withDefaults { defaults in
            let store1 = TodayLearningSlotStore(defaults: defaults) { self.scope.profileID }
            let firstScope = scope.firstResponseScope
            let initialDate = Date(timeIntervalSince1970: Double(initialQualifyingAtMs) / 1000.0)

            XCTAssertEqual(
                store1.commitFirstAttempt(text: "First response", scope: firstScope, now: initialDate),
                .committed(TodayFirstAttempt(text: "First response", submittedAt: initialDate))
            )
            let created = store1.scheduleDelayedTransferFromSavedFirstAttempt(
                for: firstScope,
                originalContextID: originalPromptID,
                attemptID: "attempt-01",
                probe: makeProbe()
            )
            guard case .created = created else {
                return XCTFail("Expected .created, got \(created)")
            }

            // Restart 1: open offline at due -> eligible.
            let store2 = TodayLearningSlotStore(defaults: defaults) { self.scope.profileID }
            guard case .scheduled(let restoredAtDue) = store2.loadDelayedTransfer(for: scope) else {
                return XCTFail("Expected scheduled transfer after restart")
            }
            let duePresentation = try XCTUnwrap(restoredAtDue.presentation(currentScope: scope, nowMs: dueAtMs))
            XCTAssertEqual(duePresentation.transferPromptID, transferPromptID)

            // Restart 2: clock rolled back before due -> hidden, dueAtMs unchanged.
            let store3 = TodayLearningSlotStore(defaults: defaults) { self.scope.profileID }
            guard case .scheduled(let rolledBack) = store3.loadDelayedTransfer(for: scope) else {
                return XCTFail("Expected scheduled transfer after rollback restart")
            }
            XCTAssertNil(rolledBack.presentation(currentScope: scope, nowMs: dueAtMs - 1))
            XCTAssertEqual(rolledBack.dueAtMs, dueAtMs)

            // Recover at due -> exact same eligible attempt.
            let recovered = try XCTUnwrap(rolledBack.presentation(currentScope: scope, nowMs: dueAtMs))
            XCTAssertEqual(recovered, duePresentation)
            XCTAssertEqual(rolledBack.first.attemptID, "attempt-01")
        }
    }

    // D7-04: Read before commit reveals no original answer/hint/model/feedback; whitespace rejected.
    @MainActor
    func testD704_ReadBeforeCommitRevealsNoHintsAndWhitespaceRejected() throws {
        try withDefaults { defaults in
            let store = TodayLearningSlotStore(defaults: defaults) { self.scope.profileID }
            let firstScope = scope.firstResponseScope
            let initialDate = Date(timeIntervalSince1970: Double(initialQualifyingAtMs) / 1000.0)

            XCTAssertEqual(
                store.commitFirstAttempt(text: "Secret original answer", scope: firstScope, now: initialDate),
                .committed(TodayFirstAttempt(text: "Secret original answer", submittedAt: initialDate))
            )
            _ = store.scheduleDelayedTransferFromSavedFirstAttempt(
                for: firstScope,
                originalContextID: originalPromptID,
                probe: makeProbe()
            )

            guard case .scheduled(let transfer) = store.loadDelayedTransfer(for: scope) else {
                return XCTFail("Expected scheduled transfer")
            }
            XCTAssertNil(transfer.committed(currentScope: scope))
            let presentation = try XCTUnwrap(transfer.presentation(currentScope: scope, nowMs: dueAtMs))
            XCTAssertFalse(presentation.hasAnyHintOrModelOrOriginalAnswer)
            XCTAssertEqual(presentation.prompt, unseenPromptText)
            XCTAssertFalse(presentation.prompt.contains("Secret original answer"))

            for blank in ["   ", "\n\t\r", "\u{0085}\u{00A0}\u{3000}"] {
                XCTAssertEqual(
                    store.commitDelayedTransfer(response: blank, scope: scope, wasUnaided: true, nowMs: dueAtMs),
                    .rejected(.blankInput)
                )
            }
            guard case .scheduled(let stillPending) = store.loadDelayedTransfer(for: scope) else {
                return XCTFail("Expected pending transfer")
            }
            XCTAssertNil(stillPending.committed(currentScope: scope))
            XCTAssertNotNil(stillPending.presentation(currentScope: scope, nowMs: dueAtMs))
        }
    }

    // D7-05: Profile/revision isolation, A->B->A token fencing, post-write recheck, and deletion cleanup.
    @MainActor
    func testD705_ScopeIsolationABAFencingPostWriteRecheckAndDeletion() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let profileA = settings.activeProfileId
            let profileB = try XCTUnwrap(
                settings.addProfile(name: "Synthetic B", avatar: "", colorHex: "", switchToNew: false)
            ).id

            let scopeA = Transfer.Scope(profileID: profileA, requestID: "request-01", revision: "r1")
            let scopeADiffRev = Transfer.Scope(profileID: profileA, requestID: "request-01", revision: "r2")
            let scopeB = Transfer.Scope(profileID: profileB, requestID: "request-01", revision: "r1")
            let initialDate = Date(timeIntervalSince1970: Double(initialQualifyingAtMs) / 1000.0)

            XCTAssertEqual(
                settings.todayLearningSlots.commitFirstAttempt(
                    text: "Original A",
                    scope: scopeA.firstResponseScope,
                    token: settings.currentActivationToken,
                    now: initialDate
                ),
                .committed(TodayFirstAttempt(text: "Original A", submittedAt: initialDate))
            )
            let tokenA1 = settings.currentActivationToken
            _ = settings.todayLearningSlots.scheduleDelayedTransferFromSavedFirstAttempt(
                for: scopeA.firstResponseScope,
                originalContextID: originalPromptID,
                probe: makeProbe(for: scopeA),
                token: tokenA1
            )

            // Switch A -> B -> A: different profile/revision cannot see A; stale tokenA1 rejected after return to A.
            settings.switchProfile(to: profileB)
            XCTAssertEqual(settings.todayLearningSlots.loadDelayedTransfer(for: scopeA), .unauthorized)
            XCTAssertEqual(settings.todayLearningSlots.loadDelayedTransfer(for: scopeB), .empty)

            settings.switchProfile(to: profileA)
            let tokenA2 = settings.currentActivationToken
            XCTAssertFalse(settings.isTokenLive(tokenA1))
            XCTAssertEqual(
                settings.todayLearningSlots.loadDelayedTransfer(for: scopeA, token: tokenA1),
                .unauthorized
            )
            XCTAssertEqual(
                settings.todayLearningSlots.loadDelayedTransfer(for: scopeADiffRev, token: tokenA2),
                .empty
            )

            guard case .scheduled(let restoredPending) = settings.todayLearningSlots.loadDelayedTransfer(
                for: scopeA,
                token: tokenA2
            ) else {
                return XCTFail("Expected pending state restored for A")
            }
            XCTAssertNil(restoredPending.committed(currentScope: scopeA))

            // Post-write A -> B -> A fault injection during commitDelayedTransfer refuses success while preserving record.
            let faultyStore = TodayLearningSlotStore(
                defaults: defaults,
                currentToken: { settings.currentActivationToken },
                isTokenLive: { settings.isTokenLive($0) },
                commitHook: { _, _, performAtomicWrite in
                    performAtomicWrite()
                    settings.switchProfile(to: profileB)
                    settings.switchProfile(to: profileA)
                    return .written
                }
            )
            let capturedBeforeFault = settings.currentActivationToken
            let faultOutcome = faultyStore.commitDelayedTransfer(
                response: "Delayed answer A",
                scope: scopeA,
                wasUnaided: true,
                token: capturedBeforeFault,
                nowMs: dueAtMs
            )
            XCTAssertEqual(faultOutcome, .rejected(.postWriteAuthorizationLost))

            // Returning to A with current live token restores completed state cleanly.
            guard case .scheduled(let restoredCompleted) = settings.todayLearningSlots.loadDelayedTransfer(
                for: scopeA,
                token: settings.currentActivationToken
            ) else {
                return XCTFail("Expected completed state restored")
            }
            XCTAssertEqual(restoredCompleted.committed(currentScope: scopeA)?.originalResponse, "Delayed answer A")

            // Profile B schedule and deletion cleanup leaves A untouched and deletes B's D7 records.
            settings.switchProfile(to: profileB)
            XCTAssertEqual(
                settings.todayLearningSlots.commitFirstAttempt(
                    text: "Original B",
                    scope: scopeB.firstResponseScope,
                    now: initialDate
                ),
                .committed(TodayFirstAttempt(text: "Original B", submittedAt: initialDate))
            )
            _ = settings.todayLearningSlots.scheduleDelayedTransferFromSavedFirstAttempt(
                for: scopeB.firstResponseScope,
                originalContextID: originalPromptID,
                probe: makeProbe(for: scopeB)
            )
            settings.switchProfile(to: profileA)
            XCTAssertTrue(settings.deleteProfile(id: profileB))
            let bPrefix = "today_delayed_transfer." + Data(profileB.utf8).base64EncodedString() + "."
            XCTAssertTrue(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(bPrefix) }.isEmpty)
            guard case .scheduled(let stillA) = settings.todayLearningSlots.loadDelayedTransfer(for: scopeA) else {
                return XCTFail("Profile A transfer must remain after deleting B")
            }
            XCTAssertEqual(stillA.committed(currentScope: scopeA)?.originalResponse, "Delayed answer A")
        }
    }

    // D7-06: Single immutable commit, replay protection, clock rollback never reopens, guided replay separate, zero forbidden side effects.
    @MainActor
    func testD706_SingleImmutableCommitReplayGuidedSeparationAndZeroForbiddenSideEffects() throws {
        try withDefaults { defaults in
            let store1 = TodayLearningSlotStore(defaults: defaults) { self.scope.profileID }
            let firstScope = scope.firstResponseScope
            let initialDate = Date(timeIntervalSince1970: Double(initialQualifyingAtMs) / 1000.0)

            XCTAssertEqual(
                store1.commitFirstAttempt(text: "Original response text", scope: firstScope, now: initialDate),
                .committed(TodayFirstAttempt(text: "Original response text", submittedAt: initialDate))
            )
            let firstKey = "today_first_response."
                + Data(scope.profileID.utf8).base64EncodedString() + "."
                + Data(scope.requestID.utf8).base64EncodedString() + "."
                + Data(scope.revision.utf8).base64EncodedString()
            let originalBytesSnapshot = try XCTUnwrap(defaults.data(forKey: firstKey))

            _ = store1.scheduleDelayedTransferFromSavedFirstAttempt(
                for: firstScope,
                originalContextID: originalPromptID,
                attemptID: "attempt-01",
                probe: makeProbe()
            )

            // Unaided flag false rejected by commitDelayedTransfer.
            XCTAssertEqual(
                store1.commitDelayedTransfer(
                    response: "Guided attempt",
                    scope: scope,
                    wasUnaided: false,
                    nowMs: dueAtMs
                ),
                .rejected(.notUnaided)
            )

            // 1. Submit valid at due -> committed once in separate D7 record; original record bytes untouched.
            let commitOutcome = store1.commitDelayedTransfer(
                response: "\u{0085}\u{00A0}My delayed transfer response  ",
                scope: scope,
                wasUnaided: true,
                nowMs: dueAtMs
            )
            guard case .committed(let committed) = commitOutcome else {
                return XCTFail("Expected .committed, got \(commitOutcome)")
            }
            XCTAssertEqual(committed.committed(currentScope: scope)?.originalResponse, "\u{0085}\u{00A0}My delayed transfer response  ")
            XCTAssertEqual(defaults.data(forKey: firstKey), originalBytesSnapshot)

            // 2. Replay same and different responses -> rejected, first delayed attempt unchanged.
            for replayText in ["\u{0085}\u{00A0}My delayed transfer response  ", "Different replacement"] {
                XCTAssertEqual(
                    store1.commitDelayedTransfer(
                        response: replayText,
                        scope: scope,
                        wasUnaided: true,
                        nowMs: dueAtMs + 5_000
                    ),
                    .rejected(.alreadyCommitted)
                )
            }

            // 3. Offline restart + clock rollback -> complete never reopens.
            let store2 = TodayLearningSlotStore(defaults: defaults) { self.scope.profileID }
            guard case .scheduled(let restarted) = store2.loadDelayedTransfer(for: scope) else {
                return XCTFail("Expected completed D7 record after restart")
            }
            XCTAssertTrue(restarted.isCompleted(currentScope: scope))
            XCTAssertNil(restarted.presentation(currentScope: scope, nowMs: dueAtMs - 1))
            XCTAssertNil(restarted.presentation(currentScope: scope, nowMs: initialQualifyingAtMs - 1_000))
            XCTAssertNil(restarted.presentation(currentScope: scope, nowMs: dueAtMs + 86_400_000))
            XCTAssertEqual(
                restarted.committed(currentScope: scope)?.originalResponse,
                "\u{0085}\u{00A0}My delayed transfer response  "
            )

            // 4. Guided replay -> tracked separately, never independent evidence, never mutates original or delayed evidence.
            let guidedOutcome = store2.recordDelayedTransferGuidedReplay(
                response: "Guided practice replay",
                scope: scope,
                nowMs: dueAtMs + 10_000
            )
            guard case .recorded(let afterGuided) = guidedOutcome else {
                return XCTFail("Expected .recorded, got \(guidedOutcome)")
            }
            XCTAssertEqual(afterGuided.committed(currentScope: scope), restarted.committed(currentScope: scope))
            XCTAssertEqual(afterGuided.recordedGuidedReplays(currentScope: scope).count, 1)
            XCTAssertEqual(afterGuided.recordedGuidedReplays(currentScope: scope).first?.isIndependentEvidence, false)
            XCTAssertEqual(afterGuided.recordedGuidedReplays(currentScope: scope).first?.response, "Guided practice replay")
            XCTAssertNil(afterGuided.presentation(currentScope: scope, nowMs: dueAtMs + 20_000))

            // 5. Verify zero forbidden side effects (no original write, XP, FSRS, streak, mastery, or audio credit).
            XCTAssertEqual(defaults.data(forKey: firstKey), originalBytesSnapshot)
            let delayedKey = "today_delayed_transfer."
                + Data(scope.profileID.utf8).base64EncodedString() + "."
                + Data(scope.requestID.utf8).base64EncodedString() + "."
                + Data(scope.revision.utf8).base64EncodedString()
            let allKeys = Set(defaults.dictionaryRepresentation().keys.filter {
                $0.hasPrefix("today_") || $0.contains("xp") || $0.contains("fsrs")
                    || $0.contains("streak") || $0.contains("mastery") || $0.contains("audio")
                    || $0.contains("coin")
            })
            XCTAssertEqual(allKeys, [firstKey, delayedKey])
        }
    }

    @MainActor
    func testCorruptStoredDelayedTransferPayloadRemainsUntouchedAndFailsClosed() throws {
        try withDefaults { defaults in
            let store = TodayLearningSlotStore(defaults: defaults) { self.scope.profileID }
            let first = Transfer.VettedFirst(
                scope: scope,
                attemptID: "attempt-01",
                originalContextID: originalPromptID,
                submittedAtMs: initialQualifyingAtMs
            )
            _ = store.scheduleDelayedTransfer(first: first, probe: makeProbe())

            let delayedKey = "today_delayed_transfer."
                + Data(scope.profileID.utf8).base64EncodedString() + "."
                + Data(scope.requestID.utf8).base64EncodedString() + "."
                + Data(scope.revision.utf8).base64EncodedString()
            let validBytes = try XCTUnwrap(defaults.data(forKey: delayedKey))
            let validJson = String(decoding: validBytes, as: UTF8.self)

            for corrupt in [
                "{",
                validJson.replacingOccurrences(of: #""version":1"#, with: #""version":2"#),
                validJson.replacingOccurrences(of: #""revision":"r1""#, with: #""revision":"r99""#),
                validJson.replacingOccurrences(of: #""dueAtMs":\#(dueAtMs)"#, with: #""dueAtMs":\#(dueAtMs + 1)"#),
                validJson.replacingOccurrences(of: #""sameSkillAndUnseenReviewed":true"#, with: #""sameSkillAndUnseenReviewed":false"#)
            ] {
                let bytes = Data(corrupt.utf8)
                defaults.set(bytes, forKey: delayedKey)
                XCTAssertEqual(store.loadDelayedTransfer(for: scope), .corrupt)
                XCTAssertEqual(
                    store.scheduleDelayedTransfer(first: first, probe: makeProbe()),
                    .rejected(.corruptExistingRecord)
                )
                XCTAssertEqual(
                    store.commitDelayedTransfer(response: "Attempt", scope: scope, wasUnaided: true, nowMs: dueAtMs),
                    .rejected(.corruptExistingRecord)
                )
                XCTAssertEqual(defaults.data(forKey: delayedKey), bytes)
            }
        }
    }

    #if DEBUG
    private func syntheticAttestation(
        scope: TodayFirstResponseScope,
        probe: TodayPreviewCandidateInput.DelayedProbe,
        reviewedPrompt: String? = nil
    ) -> TodayDelayedProbeAttestation {
        TodayDelayedProbeAttestation(
            candidateID: scope.candidateID, revision: scope.revision, originalContextID: probe.originalContextID,
            promptID: probe.promptID,
            reviewedPromptSHA256: SHA256.hash(data: Data((reviewedPrompt ?? probe.prompt).utf8))
                .map { String(format: "%02x", $0) }.joined(),
            reviewEvidenceID: "synthetic-independent-review"
        )
    }

    @MainActor
    func testDebugPreviewDelayedTransferStateLifecycle() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let firstScope = TodayFirstResponseScope(
                profileID: settings.activeProfileId,
                candidateID: "sample",
                revision: "rev-1"
            )
            let transferScope = Transfer.Scope(firstScope)
            let probe = TodayPreviewCandidateInput.DelayedProbe(
                originalContextID: "sample#write",
                promptID: "sample#probe-d7",
                prompt: "Unseen D7 probe prompt"
            )

            var previewState = TodayPrivateDelayedTransfer()
            let dueDate = Date(timeIntervalSince1970: Double(dueAtMs) / 1000.0)
            XCTAssertEqual(previewState.admission(scope: transferScope, now: dueDate, authorized: true), .checking)
            XCTAssertEqual(previewState.admission(scope: transferScope, now: dueDate, authorized: false), .unavailable)
            XCTAssertEqual(
                previewState.syncFromStore(
                    scope: firstScope,
                    probe: probe,
                    attestation: syntheticAttestation(scope: firstScope, probe: probe),
                    store: settings.todayLearningSlots,
                    token: settings.currentActivationToken
                ),
                .empty
            )

            let initialDate = Date(timeIntervalSince1970: Double(initialQualifyingAtMs) / 1000.0)
            XCTAssertEqual(previewState.admission(scope: transferScope, now: dueDate, authorized: true), .original)
            XCTAssertEqual(
                settings.todayLearningSlots.commitFirstAttempt(
                    text: "Original answer",
                    scope: firstScope,
                    token: settings.currentActivationToken,
                    now: initialDate
                ),
                .committed(TodayFirstAttempt(text: "Original answer", submittedAt: initialDate))
            )

            guard case .scheduled = previewState.syncFromStore(
                scope: firstScope,
                probe: probe,
                attestation: syntheticAttestation(scope: firstScope, probe: probe),
                store: settings.todayLearningSlots,
                token: settings.currentActivationToken
            ) else {
                return XCTFail("Expected scheduled D7 state")
            }

            let beforeDue = dueDate.addingTimeInterval(-0.001)
            XCTAssertNil(previewState.presentation(scope: transferScope, now: beforeDue))
            XCTAssertEqual(previewState.admission(scope: transferScope, now: beforeDue, authorized: true), .original)
            XCTAssertEqual(previewState.admission(scope: transferScope, now: beforeDue, authorized: false), .unavailable)
            XCTAssertEqual(previewState.admission(scope: scope, now: beforeDue, authorized: true), .unavailable)
            let openPresentation = try XCTUnwrap(previewState.presentation(scope: transferScope, now: dueDate))
            XCTAssertEqual(openPresentation.prompt, "Unseen D7 probe prompt")
            XCTAssertFalse(openPresentation.hasAnyHintOrModelOrOriginalAnswer)
            XCTAssertEqual(previewState.admission(scope: transferScope, now: dueDate, authorized: true), .observeDeadline)
            XCTAssertFalse(previewState.observeDeadline(scope: transferScope, now: dueDate, authorized: false))
            XCTAssertTrue(previewState.observeDeadline(scope: transferScope, now: dueDate, authorized: true))
            XCTAssertEqual(previewState.admission(scope: transferScope, now: dueDate, authorized: true), .due(openPresentation))

            // A forward-to-due then backward wall-clock adjustment cannot show the
            // original exercise or authorize an early response.
            XCTAssertEqual(previewState.admission(scope: transferScope, now: beforeDue, authorized: true), .clockAdjusted)
            XCTAssertEqual(
                previewState.commitUnaided(
                    "Too early after clock rollback", scope: transferScope,
                    attestation: syntheticAttestation(scope: firstScope, probe: probe), store: settings.todayLearningSlots,
                    token: settings.currentActivationToken, now: beforeDue
                ),
                .rejected(.notYetDue)
            )
            previewState.beginCheck()
            XCTAssertEqual(previewState.admission(scope: transferScope, now: beforeDue, authorized: true), .checking)
            guard case .scheduled = previewState.syncFromStore(
                scope: firstScope, probe: probe, attestation: syntheticAttestation(scope: firstScope, probe: probe),
                store: settings.todayLearningSlots, token: settings.currentActivationToken
            ) else { return XCTFail("Expected persisted schedule after rollback") }
            XCTAssertEqual(previewState.admission(scope: transferScope, now: beforeDue, authorized: true), .clockAdjusted)

            var reopened = TodayPrivateDelayedTransfer()
            guard case .scheduled = reopened.syncFromStore(
                scope: firstScope, probe: probe, attestation: syntheticAttestation(scope: firstScope, probe: probe),
                store: settings.todayLearningSlots, token: settings.currentActivationToken
            ) else { return XCTFail("Expected persisted schedule on reopened preview") }
            XCTAssertEqual(
                reopened.admission(scope: transferScope, now: beforeDue, authorized: true, observedInActivation: true),
                .clockAdjusted
            )

            let outcome = previewState.commitUnaided(
                "Delayed response",
                scope: transferScope,
                attestation: syntheticAttestation(scope: firstScope, probe: probe),
                store: settings.todayLearningSlots,
                token: settings.currentActivationToken,
                now: dueDate
            )
            guard case .committed = outcome else {
                return XCTFail("Expected committed D7 preview outcome, got \(outcome)")
            }
            XCTAssertTrue(previewState.isCompleted)
            XCTAssertNil(previewState.presentation(scope: transferScope, now: dueDate))
            XCTAssertEqual(previewState.admission(scope: transferScope, now: beforeDue, authorized: true), .complete)
        }
    }

    @MainActor
    func testDebugPreviewFailedScheduleNeverReadmitsOriginal() throws {
        try withDefaults { defaults in
            let token = ProfileActivationToken(storeInstanceID: UUID(), profileID: scope.profileID, generation: 1)
            let store = TodayLearningSlotStore(
                defaults: defaults,
                currentToken: { token },
                isTokenLive: { _ in true },
                commitHook: { key, _, write in
                    if key.hasPrefix("today_delayed_transfer.") { return .failed }
                    write()
                    return .written
                }
            )
            let firstScope = scope.firstResponseScope
            let start = Date(timeIntervalSince1970: Double(initialQualifyingAtMs) / 1000.0)
            guard case .committed = store.commitFirstAttempt(text: "Original response", scope: firstScope, token: token, now: start) else {
                return XCTFail("Expected a saved first response")
            }

            var previewState = TodayPrivateDelayedTransfer()
            let probe = TodayPreviewCandidateInput.DelayedProbe(
                originalContextID: originalPromptID,
                promptID: transferPromptID,
                prompt: unseenPromptText
            )
            XCTAssertEqual(previewState.syncFromStore(
                scope: firstScope, probe: probe,
                attestation: syntheticAttestation(scope: firstScope, probe: probe), store: store, token: token
            ), .unavailable)
            XCTAssertEqual(store.loadDelayedTransfer(for: scope, token: token), .empty)
            XCTAssertEqual(previewState.admission(scope: scope, now: start, authorized: true), .unavailable)
        }
    }

    @MainActor
    func testMissingOrMismatchedEditorialAttestationPreservesPrivatePracticeOnlyUntilDue() throws {
        try withDefaults { defaults in
            let store = TodayLearningSlotStore(defaults: defaults) { self.scope.profileID }
            let firstScope = scope.firstResponseScope
            let probe = TodayPreviewCandidateInput.DelayedProbe(
                originalContextID: originalPromptID, promptID: transferPromptID, prompt: unseenPromptText
            )
            let wrong = syntheticAttestation(scope: firstScope, probe: probe, reviewedPrompt: "Different prompt")
            let good = syntheticAttestation(scope: firstScope, probe: probe)
            let start = Date(timeIntervalSince1970: Double(initialQualifyingAtMs) / 1000.0)
            let due = Date(timeIntervalSince1970: Double(dueAtMs) / 1000.0)
            var state = TodayPrivateDelayedTransfer()
            XCTAssertEqual(state.syncFromStore(scope: firstScope, probe: probe, store: store, token: nil), .empty)
            XCTAssertEqual(state.admission(scope: scope, now: start, authorized: true), .original)
            guard case .committed = store.commitFirstAttempt(text: "Original response", scope: firstScope, now: start) else {
                return XCTFail("Expected private first response")
            }

            let unvettedOptions: [TodayDelayedProbeAttestation?] = [nil, wrong]
            for attestation in unvettedOptions {
                XCTAssertEqual(state.syncFromStore(
                    scope: firstScope, probe: probe, attestation: attestation, store: store, token: nil
                ), .unvettedUntil(dueAtMs))
                XCTAssertEqual(store.loadDelayedTransfer(for: scope), .empty)
                XCTAssertNil(state.presentation(scope: scope, now: due))
                XCTAssertEqual(state.commitUnaided("Unaided draft", scope: scope, store: store, token: nil, now: due),
                               .rejected(.notScheduled))
            }
            XCTAssertEqual(state.admission(scope: scope, now: start, authorized: true), .original)
            XCTAssertEqual(state.admission(scope: scope, now: due, authorized: true), .observeDeadline)
            XCTAssertTrue(state.observeDeadline(scope: scope, now: due, authorized: true))
            XCTAssertEqual(state.admission(scope: scope, now: due, authorized: true), .unavailable)
            XCTAssertEqual(state.admission(scope: scope, now: start, authorized: true), .clockAdjusted)

            guard case .scheduled = state.syncFromStore(
                scope: firstScope, probe: probe, attestation: good, store: store, token: nil
            ) else { return XCTFail("Only the exact separate attestation should admit the transfer") }
            let presentation = try XCTUnwrap(state.presentation(scope: scope, now: due))
            XCTAssertEqual(state.admission(scope: scope, now: due, authorized: true), .due(presentation))
            XCTAssertFalse(presentation.hasAnyHintOrModelOrOriginalAnswer)
        }
    }

    @MainActor
    func testMatchingCurrentAttestationDoesNotAdmitAnOlderDifferentPersistedPrompt() throws {
        try withDefaults { defaults in
            let store = TodayLearningSlotStore(defaults: defaults) { self.scope.profileID }
            let firstScope = scope.firstResponseScope
            let probe = TodayPreviewCandidateInput.DelayedProbe(
                originalContextID: originalPromptID, promptID: transferPromptID, prompt: unseenPromptText
            )
            let start = Date(timeIntervalSince1970: Double(initialQualifyingAtMs) / 1000.0)
            let due = Date(timeIntervalSince1970: Double(dueAtMs) / 1000.0)
            guard case .committed = store.commitFirstAttempt(text: "Original response", scope: firstScope, now: start),
                  case .created(let anchored) = store.scheduleDelayedTransferFromSavedFirstAttempt(
                    for: firstScope, originalContextID: originalPromptID,
                    probe: makeProbe(prompt: "Older different prompt")
                  ) else { return XCTFail("Expected synthetic old schedule") }

            var state = TodayPrivateDelayedTransfer()
            XCTAssertEqual(state.syncFromStore(
                scope: firstScope, probe: probe, attestation: syntheticAttestation(scope: firstScope, probe: probe),
                store: store, token: nil
            ), .rejectedIdentity(dueAtMs))
            XCTAssertEqual(state.admission(scope: scope, now: due, authorized: true), .observeDeadline)
            XCTAssertTrue(state.observeDeadline(scope: scope, now: due, authorized: true))
            XCTAssertEqual(state.admission(scope: scope, now: due, authorized: true), .unavailable)
            XCTAssertEqual(state.syncFromStore(scope: firstScope, probe: probe, store: store, token: nil),
                           .rejectedIdentity(dueAtMs))
            XCTAssertEqual(state.admission(scope: scope, now: start, authorized: true), .clockAdjusted)
            XCTAssertNil(state.presentation(scope: scope, now: due))
            XCTAssertEqual(store.loadDelayedTransfer(for: scope), .scheduled(anchored))
        }
    }


    @MainActor
    func testActionsRecheckAttestedIdentityAfterHydrationAndRejectChangedOrCorruptRecords() throws {
        try withDefaults { defaults in
            let storeID = UUID()
            var current = ProfileActivationToken(storeInstanceID: storeID, profileID: scope.profileID, generation: 1)
            let store = TodayLearningSlotStore(defaults: defaults, currentToken: { current }, isTokenLive: { $0 == current })
            let firstScope = scope.firstResponseScope
            let probe = TodayPreviewCandidateInput.DelayedProbe(
                originalContextID: originalPromptID, promptID: transferPromptID, prompt: unseenPromptText
            )
            let attestation = syntheticAttestation(scope: firstScope, probe: probe)
            let start = Date(timeIntervalSince1970: Double(initialQualifyingAtMs) / 1000.0)
            let due = Date(timeIntervalSince1970: Double(dueAtMs) / 1000.0)
            let key = "today_delayed_transfer."
                + [scope.profileID, scope.requestID, scope.revision].map { Data($0.utf8).base64EncodedString() }.joined(separator: ".")

            func changingPrompt(_ data: Data) throws -> Data {
                var record = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                var transfer = try XCTUnwrap(record["transfer"] as? [String: Any])
                var otherProbe = try XCTUnwrap(transfer["probe"] as? [String: Any])
                otherProbe["prompt"] = "A different prompt under the same key"
                transfer["probe"] = otherProbe
                record["transfer"] = transfer
                return try JSONSerialization.data(withJSONObject: record)
            }

            guard case .committed = store.commitFirstAttempt(text: "Original answer", scope: firstScope, now: start) else {
                return XCTFail("Expected synthetic first attempt")
            }
            var state = TodayPrivateDelayedTransfer()
            guard case .scheduled = state.syncFromStore(
                scope: firstScope, probe: probe, attestation: attestation, store: store, token: nil
            ) else { return XCTFail("Expected a reviewed schedule") }
            let original = try XCTUnwrap(defaults.data(forKey: key))
            let firstKeys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("today_first_response.") }
            XCTAssertEqual(firstKeys.count, 1)
            let firstKey = try XCTUnwrap(firstKeys.first)
            let firstBytes = try XCTUnwrap(defaults.data(forKey: firstKey))
            let replacements: [(Data?, DelayedTransferCommitFailure)] = [
                (try changingPrompt(original), .corruptExistingRecord),
                (Data([0xFF]), .corruptExistingRecord),
                (nil, .notScheduled)
            ]
            for (changed, expectedFailure) in replacements {
                defaults.set(original, forKey: key)
                guard case .scheduled = state.syncFromStore(
                    scope: firstScope, probe: probe, attestation: attestation, store: store, token: nil
                ) else { return XCTFail("Expected to restore reviewed schedule") }
                if let changed { defaults.set(changed, forKey: key) }
                else { defaults.removeObject(forKey: key) }
                XCTAssertEqual(state.commitUnaided(
                    "Do not store", scope: scope, attestation: attestation, store: store, token: nil, now: due
                ), .rejected(expectedFailure))
                XCTAssertEqual(defaults.data(forKey: key), changed)
                XCTAssertEqual(defaults.data(forKey: firstKey), firstBytes)
                XCTAssertEqual(state.admission(scope: scope, now: start, authorized: true), .clockAdjusted)
            }

            defaults.set(original, forKey: key)
            guard case .scheduled = state.syncFromStore(
                scope: firstScope, probe: probe, attestation: attestation, store: store, token: nil
            ), case .committed = state.commitUnaided(
                "Valid response", scope: scope, attestation: attestation, store: store, token: nil, now: due
            ) else { return XCTFail("Expected exact reviewed schedule to commit") }

            guard case .recorded = state.recordGuidedReplay(
                "Existing guided response", scope: scope, attestation: attestation,
                store: store, token: current, now: due
            ) else { return XCTFail("Expected existing guided evidence") }
            let completed = try XCTUnwrap(defaults.data(forKey: key))
            var changedRecord = try XCTUnwrap(JSONSerialization.jsonObject(with: completed) as? [String: Any])
            var changedTransfer = try XCTUnwrap(changedRecord["transfer"] as? [String: Any])
            var changedFirst = try XCTUnwrap(changedTransfer["first"] as? [String: Any])
            changedFirst["originalContextID"] = "Different original context under the same key"
            changedTransfer["first"] = changedFirst
            changedRecord["transfer"] = changedTransfer
            let changedContext = try JSONSerialization.data(withJSONObject: changedRecord)

            for changed in [try changingPrompt(completed), changedContext] {
                defaults.set(completed, forKey: key)
                guard case .scheduled = state.syncFromStore(
                    scope: firstScope, probe: probe, attestation: attestation, store: store, token: current
                ) else { return XCTFail("Expected the completed reviewed schedule") }
                defaults.set(changed, forKey: key)
                guard case .scheduled = store.loadDelayedTransfer(for: scope, token: current) else {
                    return XCTFail("Expected structurally valid but no longer attested record")
                }
                XCTAssertEqual(state.recordGuidedReplay(
                    "Do not record", scope: scope, attestation: attestation, store: store, token: current, now: due
                ), .rejected(.corruptExistingRecord))
                XCTAssertEqual(defaults.data(forKey: key), changed)
                XCTAssertEqual(defaults.data(forKey: firstKey), firstBytes)
            }

            defaults.set(completed, forKey: key)
            let stale = current
            guard case .scheduled = state.syncFromStore(
                scope: firstScope, probe: probe, attestation: attestation, store: store, token: stale
            ) else { return XCTFail("Expected previously approved coordinator") }
            current = ProfileActivationToken(storeInstanceID: storeID, profileID: "synthetic-B", generation: 2)
            XCTAssertEqual(store.loadDelayedTransfer(for: scope, token: current), .unauthorized)
            current = ProfileActivationToken(storeInstanceID: storeID, profileID: scope.profileID, generation: 3)
            XCTAssertEqual(state.recordGuidedReplay(
                "Do not record", scope: scope, attestation: attestation, store: store, token: stale, now: due
            ), .rejected(.unauthorizedOrStaleToken))
            XCTAssertEqual(defaults.data(forKey: key), completed)
            XCTAssertEqual(defaults.data(forKey: firstKey), firstBytes)
        }
    }

    #endif
}
