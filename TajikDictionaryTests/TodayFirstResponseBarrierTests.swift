#if DEBUG
import Foundation
import XCTest
@testable import TajikDictionary

final class TodayFirstResponseBarrierTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    @MainActor
    private func withDefaults(_ test: (UserDefaults) throws -> Void) throws {
        let suite = "TodayFirstResponseBarrierTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try test(defaults)
    }

    @MainActor
    func testPrivateRequestNoteUsesOnlyTheCommittedAnswerAfterExplicitReview() throws {
        let candidateID = "zt07.en.a2.request.v1"
        let revision = "b51feffc2911eb4e9e7eb2d67995bc6f352e380f975687321c04a5f6dc18e476"
        let feedback = try XCTUnwrap(TodayPrivateCommittedFeedback.admitted(candidateID: candidateID, revision: revision))
        XCTAssertNil(TodayPrivateCommittedFeedback.admitted(candidateID: candidateID, revision: "other"))
        let review = TodayPreviewCandidateInput.SelfReview(example: "Model", feedbackTg: "Намуна", committedFeedback: feedback)
        let correction = "Пас аз “I’d like” калимаи “to”-ро илова кунед: “I’d like to leave”."
        let cases: [(String, String?)] = [
            ("  I’d like leave early on Tuesday because I have a class.  ", correction),
            ("I'd like leave work early on Tuesday because I have an appointment.", correction),
            ("Could I leave work early on Tuesday because I have an exam?", nil),
            ("I'd like to leave work early on Tuesday because I have an appointment.", nil),
            ("I would like leave work early on Tuesday because I have an appointment.", nil),
            ("I'd like leave early on Tuesday because I have an exam.", nil),
            ("I'd like leave work early on Tuesday because I have a Kit.", nil),
            ("I'd like leave work early on Tuesday\nbecause I have an exam.", nil),
            ("She said, \"I'd like leave work early on Tuesday because I have an exam.\"", nil),
            ("I'd like leave work early on Tuesday because I have an exam. Is that okay?", nil)
        ]
        for (answer, expectedNote) in cases {
            try withDefaults { defaults in
                let settings = SettingsStore(defaults: defaults)
                let scope = TodayFirstResponseScope(profileID: settings.activeProfileId,
                    candidateID: candidateID, revision: revision)
                var response = TodayPrivateFirstResponse()
                response.revealSelfReview(review)
                XCTAssertNil(response.committedFeedbackTg)
                XCTAssertEqual(response.commitAndUnlock(answer, scope: scope,
                    store: settings.todayLearningSlots, token: settings.currentActivationToken, now: start),
                    .committed(TodayFirstAttempt(text: answer, submittedAt: start)))
                XCTAssertNil(response.committedFeedbackTg)
                response.revealSelfReview(review)
                XCTAssertEqual(response.revealedReview, review)
                XCTAssertEqual(response.committedFeedbackTg, expectedNote, answer)
                XCTAssertEqual(response.first, answer)
                let saved = settings.todayLearningSlots.loadFirstAttempt(for: scope)
                XCTAssertEqual(saved, .committed(TodayFirstAttempt(text: answer, submittedAt: start)))
                guard case .committed(let attempt) = saved else { return XCTFail("No saved attempt") }
                var restored = TodayPrivateFirstResponse()
                restored.restoreCommitted(attempt.text)
                XCTAssertNil(restored.committedFeedbackTg)
                restored.revealSelfReview(review)
                XCTAssertEqual(restored.committedFeedbackTg, expectedNote)
            }
        }
        var uncommitted = TodayPrivateFirstResponse()
        XCTAssertTrue(uncommitted.submit(cases[0].0))
        uncommitted.revealSelfReview(review)
        XCTAssertNil(uncommitted.committedFeedbackTg)
    }

    @MainActor
    func testRestartDurabilityPreservesImmutableFirstAttemptAndUnlocksReview() throws {
        try withDefaults { defaults in
            let settings1 = SettingsStore(defaults: defaults)
            let scope = TodayFirstResponseScope(
                profileID: settings1.activeProfileId,
                candidateID: "zt07.en.a2.request.v1",
                revision: "rev-01"
            )
            var session = TodayPrivateFirstResponse()
            let authored = TodayPreviewCandidateInput.SelfReview(example: "Model", feedbackTg: "Намуна")

            // Review cannot unlock before durable commit.
            session.revealSelfReview(authored)
            XCTAssertNil(session.revealedReview)

            let outcome = session.commitAndUnlock(
                "Ман китобро хондам.",
                scope: scope,
                store: settings1.todayLearningSlots,
                token: settings1.currentActivationToken,
                now: start
            )
            XCTAssertEqual(outcome, .committed(TodayFirstAttempt(text: "Ман китобро хондам.", submittedAt: start)))
            XCTAssertEqual(session.first, "Ман китобро хондам.")
            XCTAssertNil(session.revealedReview)

            // Explicit Review unlocks after durable commit + post-write check.
            session.revealSelfReview(authored)
            XCTAssertEqual(session.revealedReview, authored)

            // Simulate app restart with fresh SettingsStore + TodayLearningSlotStore on same defaults.
            let settings2 = SettingsStore(defaults: defaults)
            XCTAssertNotEqual(settings1.storeInstanceID, settings2.storeInstanceID)
            XCTAssertFalse(settings2.isTokenLive(settings1.currentActivationToken))
            XCTAssertTrue(settings2.isTokenLive(settings2.currentActivationToken))

            let loaded = settings2.todayLearningSlots.loadFirstAttempt(
                for: scope,
                token: settings2.currentActivationToken
            )
            XCTAssertEqual(loaded, .committed(TodayFirstAttempt(text: "Ман китобро хондам.", submittedAt: start)))

            var reopened = TodayPrivateFirstResponse()
            if case .committed(let restored) = loaded {
                reopened.restoreCommitted(restored.text)
            }
            XCTAssertEqual(reopened.first, "Ман китобро хондам.")
            XCTAssertNil(reopened.revealedReview)
            reopened.revealSelfReview(authored)
            XCTAssertEqual(reopened.revealedReview, authored)

            // Immutable: cannot overwrite committed firstAttempt after restart.
            let retry = settings2.todayLearningSlots.commitFirstAttempt(
                text: "Overwrite attempt",
                scope: scope,
                token: settings2.currentActivationToken,
                now: start.addingTimeInterval(60)
            )
            XCTAssertEqual(retry, .rejected(.alreadyCommitted))
            XCTAssertEqual(
                settings2.todayLearningSlots.loadFirstAttempt(for: scope, token: settings2.currentActivationToken),
                .committed(TodayFirstAttempt(text: "Ман китобро хондам.", submittedAt: start))
            )
        }
    }

    @MainActor
    func testScopeIsolationAcrossProfileCandidateAndRevision() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let profileA = settings.activeProfileId
            let profileB = try XCTUnwrap(settings.addProfile(name: "Learner B", avatar: "", colorHex: "")).id
            settings.switchProfile(to: profileA)

            let scopeA1 = TodayFirstResponseScope(profileID: profileA, candidateID: "cand-1", revision: "rev-1")
            let scopeA2 = TodayFirstResponseScope(profileID: profileA, candidateID: "cand-1", revision: "rev-2")
            let scopeACand2 = TodayFirstResponseScope(profileID: profileA, candidateID: "cand-2", revision: "rev-1")
            let scopeB1 = TodayFirstResponseScope(profileID: profileB, candidateID: "cand-1", revision: "rev-1")

            XCTAssertEqual(
                settings.todayLearningSlots.commitFirstAttempt(text: "Answer A1", scope: scopeA1, now: start),
                .committed(TodayFirstAttempt(text: "Answer A1", submittedAt: start))
            )
            XCTAssertEqual(settings.todayLearningSlots.loadFirstAttempt(for: scopeA2), .empty)
            XCTAssertEqual(settings.todayLearningSlots.loadFirstAttempt(for: scopeACand2), .empty)
            XCTAssertEqual(settings.todayLearningSlots.loadFirstAttempt(for: scopeB1), .unauthorized)

            XCTAssertEqual(
                settings.todayLearningSlots.commitFirstAttempt(text: "Answer A2", scope: scopeA2, now: start),
                .committed(TodayFirstAttempt(text: "Answer A2", submittedAt: start))
            )
            settings.switchProfile(to: profileB)
            XCTAssertEqual(settings.todayLearningSlots.loadFirstAttempt(for: scopeB1), .empty)
            XCTAssertEqual(
                settings.todayLearningSlots.commitFirstAttempt(text: "Answer B1", scope: scopeB1, now: start),
                .committed(TodayFirstAttempt(text: "Answer B1", submittedAt: start))
            )
        }
    }

    @MainActor
    func testPostWriteEpochRotationRefusesSuccessPreservesDiskRecordAndDeniesFreshRetry() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let profileA = settings.activeProfileId
            let profileB = try XCTUnwrap(settings.addProfile(name: "Other", avatar: "", colorHex: "")).id
            settings.switchProfile(to: profileA)

            let scope = TodayFirstResponseScope(profileID: profileA, candidateID: "cand-1", revision: "rev-1")
            let capturedToken = settings.currentActivationToken
            let authored = TodayPreviewCandidateInput.SelfReview(example: "Model", feedbackTg: "Намуна")

            // Fault injection: atomic write lands on disk, then epoch rotates A -> B -> A before post-write recheck.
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

            var session = TodayPrivateFirstResponse()
            let outcome = session.commitAndUnlock(
                "Original committed response",
                scope: scope,
                store: faultyStore,
                token: capturedToken,
                now: start
            )
            // Must refuse success and keep Review locked / model & feedback unrevealed.
            XCTAssertEqual(outcome, .rejected(.postWriteAuthorizationLost))
            XCTAssertNil(session.first)
            session.revealSelfReview(authored)
            XCTAssertNil(session.revealedReview)

            // Committed record is preserved on disk and readable under the new live token.
            let restored = settings.todayLearningSlots.loadFirstAttempt(
                for: scope,
                token: settings.currentActivationToken
            )
            XCTAssertEqual(
                restored,
                .committed(TodayFirstAttempt(text: "Original committed response", submittedAt: start))
            )

            // Retry with the new live token grants NO fresh success and never overwrites firstAttempt.
            let retryOutcome = settings.todayLearningSlots.commitFirstAttempt(
                text: "Second overwrite attempt",
                scope: scope,
                token: settings.currentActivationToken,
                now: start.addingTimeInterval(30)
            )
            XCTAssertEqual(retryOutcome, .rejected(.alreadyCommitted))
            XCTAssertEqual(
                settings.todayLearningSlots.loadFirstAttempt(for: scope, token: settings.currentActivationToken),
                .committed(TodayFirstAttempt(text: "Original committed response", submittedAt: start))
            )
        }
    }

    @MainActor
    func testFailedAndCancelledWritesFailClosedWithoutUnlockingReview() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let scope = TodayFirstResponseScope(profileID: settings.activeProfileId, candidateID: "c", revision: "r")
            let authored = TodayPreviewCandidateInput.SelfReview(example: "Model", feedbackTg: "Намуна")

            for (result, expectedFailure): (TodayLearningSlotStore.CommitWriteResult, TodayFirstAttemptCommitFailure) in [
                (.failed, .writeFailed),
                (.cancelled, .writeCancelled)
            ] {
                let store = TodayLearningSlotStore(
                    defaults: defaults,
                    currentToken: { settings.currentActivationToken },
                    isTokenLive: { settings.isTokenLive($0) },
                    commitHook: { _, _, _ in result }
                )
                var session = TodayPrivateFirstResponse()
                let outcome = session.commitAndUnlock(
                    "Attempt",
                    scope: scope,
                    store: store,
                    token: settings.currentActivationToken,
                    now: start
                )
                XCTAssertEqual(outcome, .rejected(expectedFailure))
                XCTAssertNil(session.first)
                session.revealSelfReview(authored)
                XCTAssertNil(session.revealedReview)
                XCTAssertEqual(settings.todayLearningSlots.loadFirstAttempt(for: scope), .empty)
            }

            // Faulty hook claiming .written without writing bytes also fails closed.
            let silentFailureStore = TodayLearningSlotStore(
                defaults: defaults,
                currentToken: { settings.currentActivationToken },
                isTokenLive: { settings.isTokenLive($0) },
                commitHook: { _, _, _ in .written }
            )
            XCTAssertEqual(
                silentFailureStore.commitFirstAttempt(text: "Attempt", scope: scope, now: start),
                .rejected(.writeFailed)
            )
            XCTAssertEqual(settings.todayLearningSlots.loadFirstAttempt(for: scope), .empty)
        }
    }

    @MainActor
    func testCorruptStoredPayloadRemainsUntouchedAndFailsClosed() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let scope = TodayFirstResponseScope(profileID: settings.activeProfileId, candidateID: "cand", revision: "rev")
            let key = "today_first_response."
                + Data(scope.profileID.utf8).base64EncodedString() + "."
                + Data(scope.candidateID.utf8).base64EncodedString() + "."
                + Data(scope.revision.utf8).base64EncodedString()

            XCTAssertEqual(
                settings.todayLearningSlots.commitFirstAttempt(text: "Valid", scope: scope, now: start),
                .committed(TodayFirstAttempt(text: "Valid", submittedAt: start))
            )
            let validBytes = try XCTUnwrap(defaults.data(forKey: key))
            let validJson = String(decoding: validBytes, as: UTF8.self)
            let overLimit = String(repeating: "a", count: TodayLearningSlot.maxResponseUTF16 + 1)

            for corrupt in [
                "{",
                validJson.replacingOccurrences(of: #""version":1"#, with: #""version":2"#),
                validJson.replacingOccurrences(of: #""revision":"rev""#, with: #""revision":"other""#),
                validJson.replacingOccurrences(of: #""text":"Valid""#, with: #""text":"   ""#),
                validJson.replacingOccurrences(of: #""text":"Valid""#, with: #""text":"\#(overLimit)""#)
            ] {
                let bytes = Data(corrupt.utf8)
                defaults.set(bytes, forKey: key)
                XCTAssertEqual(settings.todayLearningSlots.loadFirstAttempt(for: scope), .corrupt)
                XCTAssertEqual(
                    settings.todayLearningSlots.commitFirstAttempt(text: "Retry", scope: scope, now: start),
                    .rejected(.corruptExistingRecord)
                )
                XCTAssertEqual(defaults.data(forKey: key), bytes)
            }
        }
    }

    @MainActor
    func testDuplicateCallbackAndReentrantSubmitFailClosed() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let scope = TodayFirstResponseScope(profileID: settings.activeProfileId, candidateID: "cand", revision: "rev")

            // 1. Re-entrant commit inside commitHook fails closed with duplicateInFlight.
            var reentrantOutcome: TodayFirstAttemptCommitOutcome?
            var reentrantStore: TodayLearningSlotStore!
            reentrantStore = TodayLearningSlotStore(
                defaults: defaults,
                currentToken: { settings.currentActivationToken },
                isTokenLive: { settings.isTokenLive($0) },
                commitHook: { _, _, performWrite in
                    reentrantOutcome = reentrantStore.commitFirstAttempt(
                        text: "Second",
                        scope: scope,
                        now: self.start
                    )
                    performWrite()
                    return .written
                }
            )
            XCTAssertEqual(
                reentrantStore.commitFirstAttempt(text: "First", scope: scope, now: start),
                .committed(TodayFirstAttempt(text: "First", submittedAt: start))
            )
            XCTAssertEqual(reentrantOutcome, .rejected(.duplicateInFlight))

            // 2. Duplicate completion callback on async commit hook delivers outcome only once.
            let scope2 = TodayFirstResponseScope(profileID: settings.activeProfileId, candidateID: "cand2", revision: "rev")
            var outcomes: [TodayFirstAttemptCommitOutcome] = []
            var inFlightDuringWrite: TodayFirstAttemptCommitOutcome?
            settings.todayLearningSlots.commitFirstAttempt(
                text: "Once",
                scope: scope2,
                now: start,
                asyncHook: { _, _, performWrite, finish in
                    performWrite()
                    settings.todayLearningSlots.commitFirstAttempt(
                        text: "Concurrent",
                        scope: scope2,
                        now: self.start,
                        asyncHook: { _, _, _, _ in XCTFail("Should not invoke hook while in flight") },
                        completion: { inFlightDuringWrite = $0 }
                    )
                    finish(.written)
                    finish(.written)
                },
                completion: { outcomes.append($0) }
            )
            XCTAssertEqual(inFlightDuringWrite, .rejected(.duplicateInFlight))
            XCTAssertEqual(outcomes, [.committed(TodayFirstAttempt(text: "Once", submittedAt: start))])
        }
    }

    @MainActor
    func testABARotationAndActivationGenerationLifecycleRejectsStaleTokens() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let profileA = settings.activeProfileId
            let tokenA1 = settings.currentActivationToken
            XCTAssertTrue(settings.isTokenLive(tokenA1))

            // Profile create (without switching) still increments generation.
            let genBeforeCreate = settings.profileActivationGeneration
            let profileB = try XCTUnwrap(
                settings.addProfile(name: "B", avatar: "", colorHex: "", switchToNew: false)
            ).id
            XCTAssertGreaterThan(settings.profileActivationGeneration, genBeforeCreate)
            XCTAssertFalse(settings.isTokenLive(tokenA1))

            // A -> B -> A invalidates tokens captured before the switch.
            let tokenA2 = settings.currentActivationToken
            XCTAssertTrue(settings.isTokenLive(tokenA2))
            settings.switchProfile(to: profileB)
            let tokenB = settings.currentActivationToken
            XCTAssertTrue(settings.isTokenLive(tokenB))
            settings.switchProfile(to: profileA)
            let tokenA3 = settings.currentActivationToken
            XCTAssertTrue(settings.isTokenLive(tokenA3))
            XCTAssertFalse(settings.isTokenLive(tokenA2))
            XCTAssertFalse(settings.isTokenLive(tokenB))

            let scope = TodayFirstResponseScope(profileID: profileA, candidateID: "cand", revision: "rev")
            XCTAssertEqual(
                settings.todayLearningSlots.commitFirstAttempt(text: "Stale", scope: scope, token: tokenA2, now: start),
                .rejected(.unauthorizedOrStaleToken)
            )
            XCTAssertEqual(settings.todayLearningSlots.loadFirstAttempt(for: scope, token: tokenA2), .unauthorized)
            XCTAssertEqual(settings.todayLearningSlots.loadFirstAttempt(for: scope, token: tokenA3), .empty)

            // In-place eligibility change (adult -> child -> adult) increments generation and revokes liveness.
            let genBeforeChild = settings.profileActivationGeneration
            let active = settings.activeProfile
            settings.updateProfile(id: active.id, name: active.name, avatar: active.avatar, colorHex: active.colorHex, kind: .child)
            XCTAssertGreaterThan(settings.profileActivationGeneration, genBeforeChild)
            XCTAssertFalse(settings.isTokenLive(tokenA3))
            XCTAssertFalse(settings.isTokenLive(settings.currentActivationToken))

            let genBeforeAdult = settings.profileActivationGeneration
            settings.updateProfile(id: active.id, name: active.name, avatar: active.avatar, colorHex: active.colorHex, kind: .adult)
            XCTAssertGreaterThan(settings.profileActivationGeneration, genBeforeAdult)
            XCTAssertTrue(settings.isTokenLive(settings.currentActivationToken))

            // Delete increments generation.
            let tokenBeforeDelete = settings.currentActivationToken
            XCTAssertTrue(settings.deleteProfile(id: profileB))
            XCTAssertFalse(settings.isTokenLive(tokenBeforeDelete))

            // Restore (upsertImportedProfile) increments generation.
            let tokenBeforeRestore = settings.currentActivationToken
            let restoredProfile = LearnerProfile(
                id: profileA, name: active.name, avatar: active.avatar,
                colorHex: active.colorHex, kind: .adult, createdAtMs: active.createdAtMs
            )
            XCTAssertNotNil(
                settings.upsertImportedProfile(
                    restoredProfile,
                    settingsBackup: .init(studyMode: DictionaryMode.tjEn.rawValue, dailyGoal: 10),
                    makeActive: true
                )
            )
            XCTAssertFalse(settings.isTokenLive(tokenBeforeRestore))
            XCTAssertTrue(settings.isTokenLive(settings.currentActivationToken))
        }
    }

    @MainActor
    func testOptInFirstResponseFilesAcknowledgeOnlyPublishedBytesAndRestoreFromAnotherStore() throws {
        try withDefaults { writerDefaults in
            try withDefaults { readerDefaults in
                let fm = FileManager.default
                let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                defer { try? fm.removeItem(at: root) }
                let profile = "synthetic-profile"
                let candidate = "zt07.en.a2.request.v1"
                let revision = "b51feffc2911eb4e9e7eb2d67995bc6f352e380f975687321c04a5f6dc18e476"
                let scope = TodayFirstResponseScope(profileID: profile, candidateID: candidate, revision: revision)
                let note = try XCTUnwrap(TodayPrivateCommittedFeedback.admitted(candidateID: candidate, revision: revision))
                let review = TodayPreviewCandidateInput.SelfReview(example: "Model", feedbackTg: "Намуна", committedFeedback: note)
                let answer = "I’d like leave work early on Tuesday because I have an appointment."
                let expected = TodayFirstAttempt(text: answer, submittedAt: start)
                let writerToken = ProfileActivationToken(storeInstanceID: UUID(), profileID: profile, generation: 1)
                let files = TodayLearningSlotStore.FirstResponseFiles(root: root)

                let falseAck = TodayLearningSlotStore(defaults: writerDefaults, currentToken: { writerToken },
                    isTokenLive: { $0 == writerToken }, commitHook: { _, _, _ in .written }, firstResponseFiles: files)
                var failed = TodayPrivateFirstResponse()
                XCTAssertEqual(failed.commitAndUnlock(answer, scope: scope, store: falseAck, token: writerToken, now: start),
                               .rejected(.writeFailed))
                XCTAssertEqual(falseAck.loadFirstAttempt(for: scope, token: writerToken), .empty)
                failed.revealSelfReview(review)
                XCTAssertNil(failed.first)
                XCTAssertNil(failed.revealedReview)
                XCTAssertNil(failed.committedFeedbackTg)

                let writer = TodayLearningSlotStore(defaults: writerDefaults, currentToken: { writerToken },
                    isTokenLive: { $0 == writerToken }, firstResponseFiles: files)
                var sent = TodayPrivateFirstResponse()
                XCTAssertEqual(sent.commitAndUnlock(answer, scope: scope, store: writer, token: writerToken, now: start),
                               .committed(expected))
                XCTAssertEqual(sent.first, answer)
                XCTAssertNil(sent.revealedReview)

                let dirs = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                XCTAssertEqual(dirs.count, 1)
                let records = try fm.contentsOfDirectory(at: try XCTUnwrap(dirs.first), includingPropertiesForKeys: nil)
                XCTAssertEqual(records.count, 1)
                let sealed = try XCTUnwrap(records.first)
                let originalBytes = try Data(contentsOf: sealed)

                // A fresh adapter, defaults suite, and token authority can restore only from disk.
                let readerID = UUID()
                let stale = ProfileActivationToken(storeInstanceID: readerID, profileID: profile, generation: 1)
                let current = ProfileActivationToken(storeInstanceID: readerID, profileID: profile, generation: 2)
                var active = stale
                let reader = TodayLearningSlotStore(defaults: readerDefaults, currentToken: { active },
                    isTokenLive: { $0 == active }, firstResponseFiles: .init(root: root))
                active = current

                let wrongRevision = TodayFirstResponseScope(profileID: profile, candidateID: candidate, revision: revision + "-other")
                let wrongProfile = TodayFirstResponseScope(profileID: "other", candidateID: candidate, revision: revision)
                let denied: [(TodayFirstAttemptLoadState, TodayFirstAttemptLoadState)] = [
                    (reader.loadFirstAttempt(for: scope, token: writerToken), .unauthorized),
                    (reader.loadFirstAttempt(for: scope, token: stale), .unauthorized),
                    (reader.loadFirstAttempt(for: wrongRevision, token: current), .empty),
                    (reader.loadFirstAttempt(for: wrongProfile, token: current), .unauthorized)
                ]
                func restored(_ result: TodayFirstAttemptLoadState) -> TodayPrivateFirstResponse {
                    var state = TodayPrivateFirstResponse()
                    if case .committed(let attempt) = result { state.restoreCommitted(attempt.text) }
                    return state
                }
                for (result, denial) in denied {
                    XCTAssertEqual(result, denial)
                    var locked = restored(result)
                    locked.revealSelfReview(review)
                    XCTAssertNil(locked.first)
                    XCTAssertNil(locked.revealedReview)
                    XCTAssertNil(locked.committedFeedbackTg)
                }
                let loaded = reader.loadFirstAttempt(for: scope, token: current)
                XCTAssertEqual(loaded, .committed(expected))
                var reopened = restored(loaded)
                XCTAssertEqual(reopened.first, answer)
                XCTAssertNil(reopened.revealedReview)
                XCTAssertNil(reopened.committedFeedbackTg)
                reopened.revealSelfReview(review)
                XCTAssertEqual(reopened.revealedReview, review)
                XCTAssertEqual(reopened.committedFeedbackTg,
                               "Пас аз “I’d like” калимаи “to”-ро илова кунед: “I’d like to leave”.")

                XCTAssertEqual(reader.commitFirstAttempt(text: "Replacement", scope: scope,
                    token: current, now: start.addingTimeInterval(60)), .rejected(.alreadyCommitted))
                XCTAssertEqual(reader.loadFirstAttempt(for: scope, token: current), .committed(expected))
                XCTAssertEqual(try Data(contentsOf: sealed), originalBytes)
            }
        }
    }

    @MainActor
    func testOptInFirstResponseImportsLegacyOnlyWhenAbsentAndRetainsLegacyBytes() throws {
        try withDefaults { defaults in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let files = TodayLearningSlotStore.FirstResponseFiles(root: root)
            let profile = "synthetic-profile"
            let token = ProfileActivationToken(storeInstanceID: UUID(), profileID: profile, generation: 1)
            let scope = TodayFirstResponseScope(profileID: profile, candidateID: "candidate", revision: "r1")
            let key = "today_first_response."
                + [scope.profileID, scope.candidateID, scope.revision].map { Data($0.utf8).base64EncodedString() }.joined(separator: ".")
            let legacy = TodayLearningSlotStore(defaults: defaults, currentToken: { token }, isTokenLive: { _ in true })
            let expected = TodayFirstAttempt(text: "Saved legacy response", submittedAt: start)
            XCTAssertEqual(legacy.commitFirstAttempt(text: expected.text, scope: scope, now: start), .committed(expected))
            let original = try XCTUnwrap(defaults.data(forKey: key))
            let reader = TodayLearningSlotStore(defaults: defaults, currentToken: { token },
                isTokenLive: { _ in true }, firstResponseFiles: files)

            // A non-directory storage root cannot accept migration. No legacy bytes may be deleted.
            try Data([0x01]).write(to: root)
            XCTAssertEqual(reader.loadFirstAttempt(for: scope), .corrupt)
            XCTAssertEqual(defaults.data(forKey: key), original)
            try FileManager.default.removeItem(at: root)

            XCTAssertEqual(reader.loadFirstAttempt(for: scope), .committed(expected))
            XCTAssertEqual(files.read(profileID: profile, key: key), .bytes(original))
            XCTAssertEqual(defaults.data(forKey: key), original)
            let invalid = Data([0x02])
            try invalid.write(to: files.location(profileID: profile, key: key), options: .atomic)
            XCTAssertEqual(reader.loadFirstAttempt(for: scope), .corrupt)
            XCTAssertEqual(files.read(profileID: profile, key: key), .bytes(invalid))
            XCTAssertEqual(defaults.data(forKey: key), original)
        }
    }


    @MainActor
    func testCompetingFirstResponsePublishCannotReplaceWinner() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = TodayLearningSlotStore.FirstResponseFiles(root: root)
        let second = TodayLearningSlotStore.FirstResponseFiles(root: root)
        let winner = Data([0x01]), loser = Data([0x02])
        // Two writers observed absence; only the first namespace publication owns this slot.
        XCTAssertEqual(first.read(profileID: "A", key: "same"), .missing)
        XCTAssertEqual(second.read(profileID: "A", key: "same"), .missing)
        try first.write(winner, profileID: "A", key: "same")
        XCTAssertThrowsError(try second.write(loser, profileID: "A", key: "same"))
        XCTAssertEqual(second.read(profileID: "A", key: "same"), .bytes(winner))
    }

    @MainActor
    func testOptInFileCleanupOnlyRemovesInactiveProfileAndItsPendingFiles() throws {
        try withDefaults { defaults in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let files = TodayLearningSlotStore.FirstResponseFiles(root: root)
            let token = ProfileActivationToken(storeInstanceID: UUID(), profileID: "AB", generation: 1)
            let store = TodayLearningSlotStore(defaults: defaults, currentToken: { token },
                isTokenLive: { _ in true }, firstResponseFiles: files)
            let a = Data([0x01]), b = Data([0x02])
            try files.write(a, profileID: "A", key: "same")
            try files.write(b, profileID: "AB", key: "same")
            let pendingA = files.location(profileID: "A", key: "same").deletingLastPathComponent().appendingPathComponent(".pending-a")
            let pendingB = files.location(profileID: "AB", key: "same").deletingLastPathComponent().appendingPathComponent(".pending-b")
            try a.write(to: pendingA)
            try b.write(to: pendingB)
            defaults.set(a, forKey: "today_first_response.QQ==.legacy")

            XCTAssertEqual(files.read(profileID: "A", key: "same"), .bytes(a))
            XCTAssertEqual(files.read(profileID: "AB", key: "same"), .bytes(b))
            XCTAssertEqual(store.removeOptInFirstResponseFiles(forRetiredProfile: " "), .invalidProfile)
            XCTAssertEqual(store.removeOptInFirstResponseFiles(forRetiredProfile: "AB"), .profileStillActive)
            XCTAssertEqual(store.removeOptInFirstResponseFiles(forRetiredProfile: "A"), .removedOrAbsent)
            XCTAssertEqual(store.removeOptInFirstResponseFiles(forRetiredProfile: "A"), .removedOrAbsent)
            XCTAssertEqual(files.read(profileID: "A", key: "same"), .missing)
            XCTAssertFalse(FileManager.default.fileExists(atPath: pendingA.path))
            XCTAssertEqual(files.read(profileID: "AB", key: "same"), .bytes(b))
            XCTAssertEqual(try Data(contentsOf: pendingB), b)
            XCTAssertEqual(defaults.data(forKey: "today_first_response.QQ==.legacy"), a)
        }
    }

    @MainActor
    func testFinishedAsyncHookCannotMakeLatePublication() throws {
        try withDefaults { defaults in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let files = TodayLearningSlotStore.FirstResponseFiles(root: root)
            let profile = "synthetic-profile"
            let token = ProfileActivationToken(storeInstanceID: UUID(), profileID: profile, generation: 1)
            let scope = TodayFirstResponseScope(profileID: profile, candidateID: "candidate", revision: "r1")
            let store = TodayLearningSlotStore(defaults: defaults, currentToken: { token },
                isTokenLive: { _ in true }, firstResponseFiles: files)
            var delayedWrite: (@MainActor () -> Void)?
            var completions: [TodayFirstAttemptCommitOutcome] = []
            store.commitFirstAttempt(text: "Late response", scope: scope, now: start, asyncHook: { _, _, write, finish in
                delayedWrite = write
                finish(.written)
                finish(.written)
            }) { completions.append($0) }
            XCTAssertEqual(completions, [.rejected(.writeFailed)])

            let late = try XCTUnwrap(delayedWrite)
            late()
            XCTAssertEqual(completions, [.rejected(.writeFailed)])
            XCTAssertEqual(store.loadFirstAttempt(for: scope), .empty)
            let expected = TodayFirstAttempt(text: "Actual first response", submittedAt: start)
            XCTAssertEqual(store.commitFirstAttempt(text: expected.text, scope: scope, now: start), .committed(expected))
            late()
            XCTAssertEqual(store.loadFirstAttempt(for: scope), .committed(expected))
        }
    }

    @MainActor
    func testOptInCleanupDefersRetiredProfileWithOutstandingCommit() throws {
        try withDefaults { defaults in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let files = TodayLearningSlotStore.FirstResponseFiles(root: root)
            let storeID = UUID()
            let a = ProfileActivationToken(storeInstanceID: storeID, profileID: "A", generation: 1)
            let b = ProfileActivationToken(storeInstanceID: storeID, profileID: "B", generation: 2)
            var current = a
            let store = TodayLearningSlotStore(defaults: defaults, currentToken: { current },
                isTokenLive: { $0.generation == current.generation }, firstResponseFiles: files)
            let scope = TodayFirstResponseScope(profileID: "A", candidateID: "candidate", revision: "r1")
            var finishWrite: (@MainActor (TodayLearningSlotStore.CommitWriteResult) -> Void)?
            var lateWrite: (@MainActor () -> Void)?
            store.commitFirstAttempt(text: "Old profile response", scope: scope, now: start, asyncHook: { _, _, write, finish in
                finishWrite = finish
                lateWrite = write
            }) { _ in }
            current = b
            XCTAssertEqual(store.removeOptInFirstResponseFiles(forRetiredProfile: "A"), .writeInFlight)
            try XCTUnwrap(finishWrite)(.cancelled)
            XCTAssertEqual(store.removeOptInFirstResponseFiles(forRetiredProfile: "A"), .removedOrAbsent)
            try XCTUnwrap(lateWrite)()
            current = ProfileActivationToken(storeInstanceID: storeID, profileID: "A", generation: 3)
            XCTAssertEqual(store.loadFirstAttempt(for: scope), .empty)
        }
    }


    @MainActor
    func testOptInStorageRequiresExactUTF8ScopeIncludingCanonicalVariants() throws {
        try withDefaults { defaults in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let files = TodayLearningSlotStore.FirstResponseFiles(root: root)
            let token = ProfileActivationToken(storeInstanceID: UUID(), profileID: "A", generation: 1)
            let writer = TodayLearningSlotStore(defaults: defaults, currentToken: { token },
                isTokenLive: { _ in true }, firstResponseFiles: files)
            let first = TodayFirstResponseScope(profileID: "A", candidateID: "\u{00E9}", revision: "r1")
            let variant = TodayFirstResponseScope(profileID: "A", candidateID: "e\u{0301}", revision: "r1")
            func key(_ scope: TodayFirstResponseScope) -> String {
                "today_first_response." + [scope.profileID, scope.candidateID, scope.revision]
                    .map { Data($0.utf8).base64EncodedString() }.joined(separator: ".")
            }
            XCTAssertEqual(first.candidateID, variant.candidateID)
            XCTAssertNotEqual(key(first), key(variant))
            let expected = TodayFirstAttempt(text: "First response", submittedAt: start)
            XCTAssertEqual(writer.commitFirstAttempt(text: expected.text, scope: first, now: start), .committed(expected))
            XCTAssertEqual(writer.loadFirstAttempt(for: variant), .empty)

            // Seed a well-formed record for the other byte-exact scope at this slot.
            let original = try Data(contentsOf: files.location(profileID: "A", key: key(first)))
            defaults.set(original, forKey: key(variant))
            XCTAssertEqual(writer.commitFirstAttempt(text: "New response", scope: variant, now: start),
                           .rejected(.corruptExistingRecord))
            XCTAssertEqual(writer.loadFirstAttempt(for: variant), .corrupt)
            XCTAssertEqual(files.read(profileID: "A", key: key(variant)), .missing)
            try files.write(original, profileID: "A", key: key(variant))
            XCTAssertEqual(writer.loadFirstAttempt(for: variant), .corrupt)
            XCTAssertEqual(writer.loadFirstAttempt(for: first), .committed(expected))
        }
    }

}
#endif
