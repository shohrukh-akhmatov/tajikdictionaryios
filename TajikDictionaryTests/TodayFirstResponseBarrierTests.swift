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
}
#endif
