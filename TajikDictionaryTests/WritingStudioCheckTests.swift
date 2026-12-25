import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

final class WritingStudioCheckTests: XCTestCase {
    private let identity = NSObject()
    private let otherIdentity = NSObject()
    private let activation = UUID()
    private let session = UUID()
    private let access = UUID()
    private let visit = UUID()
    private let revision = UUID()

    private func owner(profile: String = "learner-a", role: String = "adult",
                       created: Int64 = 1, activation: UUID? = nil, session: UUID? = nil,
                       mode: DictionaryMode = .tjEn, differentContext: Bool = false,
                       plan: StudyPlan = .free, access: UUID? = nil) -> WritingStudioOwner {
        WritingStudioOwner(settingsID: ObjectIdentifier(identity), profileID: Array(profile.utf8),
                           profileCreatedAtMs: created, role: role, activation: activation ?? self.activation,
                           session: session ?? self.session, mode: mode,
                           studyPlan: plan, writingAccessActivation: access ?? self.access,
                           contextID: ObjectIdentifier(differentContext ? otherIdentity : identity),
                           containerID: ObjectIdentifier(identity))
    }

    private func check(owner: WritingStudioOwner? = nil, visit: UUID? = nil, revision: UUID? = nil,
                       draft: String = "I goes to market.", level: String = "B1", prompt: String = "p_b1_study",
                       due: [String] = ["market"], targets: [String] = ["practice"]) -> WritingStudioCheck {
        WritingStudioCheck(owner: owner ?? self.owner(), visit: visit ?? self.visit,
                           revision: revision ?? self.revision, draft: Array(draft.utf8),
                           level: level, promptID: prompt,
                           dueWords: due.map { Array($0.utf8) }, targetWords: targets.map { Array($0.utf8) })
    }

    func testCurrentAdvisoryAndEveryDraftOrPromptChange() {
        let current = check()
        XCTAssertTrue(current.admits(check(), isCancelled: false))
        XCTAssertFalse(current.admits(check(), isCancelled: true))
        XCTAssertFalse(current.admits(nil, isCancelled: false))
        XCTAssertFalse(current.admits(check(draft: "I go to the market."), isCancelled: false))
        XCTAssertFalse(current.admits(check(revision: UUID()), isCancelled: false)) // edit then undo
        XCTAssertFalse(current.admits(check(level: "A2"), isCancelled: false))
        XCTAssertFalse(current.admits(check(prompt: "p_a2_weekend"), isCancelled: false))
        XCTAssertFalse(current.admits(check(due: ["friend"]), isCancelled: false))
        XCTAssertFalse(current.admits(check(targets: ["review"]), isCancelled: false))
        XCTAssertFalse(check(draft: "é").admits(check(draft: "e\u{301}"), isCancelled: false))
    }

    func testNewVisitOrLearnerAuthorityNeverReceivesOldResult() {
        let current = check()
        for candidate in [
            check(visit: UUID()),
            check(owner: owner(profile: "learner-b")),
            check(owner: owner(role: "child")),
            check(owner: owner(created: 2)),
            check(owner: owner(activation: UUID())),
            check(owner: owner(session: UUID())),
            check(owner: owner(mode: .tjRu)),
            check(owner: owner(differentContext: true)),
            check(owner: owner(plan: .plus)),
            check(owner: owner(access: UUID())),
        ] {
            XCTAssertFalse(current.admits(candidate, isCancelled: false))
        }
    }

    func testSameOwnerSuspensionRequiresExplicitFreshVisitAndRejectsOldAdvisory() throws {
        let current = owner()
        var lifecycle = WritingStudioVisitLifecycle()
        let first = try XCTUnwrap(lifecycle.begin(owner: current, current: current, foreground: true))
        let old = check(owner: current, visit: first)
        XCTAssertTrue(lifecycle.suspend(owner: current, current: current))
        let ticket = try XCTUnwrap(lifecycle.resumeTicket)
        XCTAssertNil(lifecycle.visit)
        XCTAssertTrue(lifecycle.suspend(owner: current, current: current))
        XCTAssertEqual(lifecycle.resumeTicket, ticket)
        XCTAssertNil(lifecycle.begin(owner: current, current: current, foreground: true))
        XCTAssertNil(lifecycle.resume(ticket, owner: current, current: current, foreground: false))
        XCTAssertNil(lifecycle.resume(UUID(), owner: current, current: current, foreground: true))
        XCTAssertEqual(lifecycle.resumeTicket, ticket)
        let resumed = try XCTUnwrap(lifecycle.resume(ticket, owner: current, current: current, foreground: true))
        XCTAssertNotEqual(first, resumed)
        XCTAssertNil(lifecycle.resumeTicket)
        XCTAssertFalse(old.admits(check(owner: current, visit: resumed), isCancelled: false))
        XCTAssertNil(lifecycle.resume(ticket, owner: current, current: current, foreground: true))
        var charges = 0
        XCTAssertFalse(WritingStudioFeedbackAdmission.acceptResult(request: old,
            current: check(owner: current, visit: resumed), completed: nil, isCancelled: false,
            wordCount: 3, remaining: 10) { charges += 1; return true })
        XCTAssertEqual(charges, 0)
    }

    func testSuspendedUncertainOrReplacedAuthorityIsPermanentlyRetired() throws {
        let original = owner()
        let candidates: [WritingStudioOwner?] = [nil, owner(profile: "other"), owner(created: 2),
            owner(activation: UUID()), owner(session: UUID()), owner(differentContext: true),
            owner(plan: .plus), owner(access: UUID())]
        for changed in candidates {
            var lifecycle = WritingStudioVisitLifecycle()
            XCTAssertNotNil(lifecycle.begin(owner: original, current: original, foreground: true))
            XCTAssertTrue(lifecycle.suspend(owner: original, current: original))
            let ticket = try XCTUnwrap(lifecycle.resumeTicket)
            XCTAssertNil(lifecycle.resume(ticket, owner: original, current: changed, foreground: true))
            XCTAssertNil(lifecycle.resumeTicket)
            XCTAssertNil(lifecycle.visit)
            XCTAssertNil(lifecycle.begin(owner: original, current: original, foreground: true))
            XCTAssertNil(lifecycle.resume(ticket, owner: original, current: original, foreground: true))
        }
    }

    @MainActor
    func testWritingAccessActivationTracksActualPlanChangesIncludingABA() throws {
        let name = "writing-access-fixture-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = SettingsStore(defaults: defaults)
        let first = settings.writingAccessActivation
        settings.studyPlan = .free
        XCTAssertEqual(settings.writingAccessActivation, first)
        settings.studyPlan = .plus
        let second = settings.writingAccessActivation
        XCTAssertNotEqual(second, first)
        settings.studyPlan = .free
        XCTAssertNotEqual(settings.writingAccessActivation, first)
        XCTAssertNotEqual(settings.writingAccessActivation, second)
    }

    @MainActor
    func testForgedMatchingOriginWithUnregisteredContainerCannotReadWritingDraftScope() throws {
        let name = "writing-owner-fixture-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = SettingsStore(defaults: defaults)
        let foreign = try ModelContainer(for: FavoriteItem.self,
                                         configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = foreign.mainContext
        let origin = SavedWordProfileOrigin(profileID: settings.activeProfileId,
                                            activation: settings.savedWordActivation,
                                            containerID: ObjectIdentifier(foreign))
        XCTAssertTrue(origin.isCurrent(settings: settings, context: context))
        XCTAssertNil(settings.registeredModelContainerID(for: settings.activeProfileId))
        XCTAssertNil(WritingStudioOwner.verified(origin, context: context, settings: settings))
    }

    func testFeedbackAdmissionChargesOnlySuccessfulCurrentDistinctResult() {
        let request = check()
        var charges = 0
        func accept(current: WritingStudioCheck? = nil, sameCurrent: Bool = true,
                    completed: WritingStudioCheck? = nil, cancelled: Bool = false,
                    count: Int = 1, remaining: Int? = 10, budgetAllows: Bool = true,
                    candidate: WritingStudioCheck? = nil) -> Bool {
            let expected = candidate ?? request
            return WritingStudioFeedbackAdmission.acceptResult(request: expected,
                current: sameCurrent ? expected : current, completed: completed,
                isCancelled: cancelled, wordCount: count, remaining: remaining) {
                    charges += 1
                    return budgetAllows
                }
        }
        XCTAssertFalse(accept(current: check(revision: UUID()), sameCurrent: false))
        XCTAssertFalse(accept(current: nil, sameCurrent: false))
        XCTAssertFalse(accept(cancelled: true))
        XCTAssertFalse(accept(count: 0))
        XCTAssertFalse(accept(candidate: check(draft: "  ")))
        XCTAssertFalse(accept(candidate: check(draft: "...")))
        XCTAssertFalse(accept(completed: request))
        XCTAssertFalse(accept(remaining: 0))
        XCTAssertEqual(charges, 0)
        XCTAssertTrue(accept())
        XCTAssertFalse(accept(completed: request))
        XCTAssertEqual(charges, 1)
        XCTAssertTrue(accept(candidate: check(revision: UUID(), draft: "I have a new draft.")))
        XCTAssertFalse(accept(budgetAllows: false))
        XCTAssertTrue(accept(remaining: nil)) // paid plan has unlimited check admission.
        XCTAssertEqual(charges, 4)
    }

    func testActualOfflineAnalyzerReturnsAdvisoryIssuesForCurrentRequest() async {
        let current = check()
        let result = await WritingAnalyzer.analyzeAsync(
            text: String(decoding: current.draft, as: UTF8.self),
            dueWords: current.dueWords.map { String(decoding: $0, as: UTF8.self) },
            targetWords: current.targetWords.map { String(decoding: $0, as: UTF8.self) })
        XCTAssertTrue(current.admits(check(), isCancelled: false))
        XCTAssertFalse(result.issues.isEmpty)
        XCTAssertFalse(current.admits(check(revision: UUID()), isCancelled: false))
    }
}
