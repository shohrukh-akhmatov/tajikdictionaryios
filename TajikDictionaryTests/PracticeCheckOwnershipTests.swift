import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

final class PracticeCheckOwnershipTests: XCTestCase {
    private final class WithholdingDefaults: UserDefaults, @unchecked Sendable {
        var withholdPracticeWrite = false
        var unexpectedPracticeBytes: Data?
        private(set) var practiceWriteAttempts = 0

        override func set(_ value: Any?, forKey defaultName: String) {
            if defaultName.hasPrefix("english_practice_v1_") {
                practiceWriteAttempts += 1
                if withholdPracticeWrite { return }
                if let unexpectedPracticeBytes {
                    self.unexpectedPracticeBytes = nil
                    super.set(unexpectedPracticeBytes, forKey: defaultName)
                    return
                }
            }
            super.set(value, forKey: defaultName)
        }

        func injectExternalValue(_ bytes: Data, forKey key: String) {
            super.set(bytes, forKey: key)
        }
    }

    @MainActor
    func testQuickContinuationPreservesReportAcrossDenialAndRejectsDuplicateOrStaleAttempt() throws {
        try withFixture { settings, defaults in
            let payload = try DiagnosticLoader.loadBundled()
            let quick = DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, mode: .quick)
            while let item = quick.nextItem() {
                quick.submitResponse(item: item, response: .init(itemId: item.id))
            }
            let report = DiagnosticPlacementEngine.evaluate(payload: payload, mode: .quick,
                responses: quick.recordedResponses(), skipListening: false)
            let ctx = try settings.modelContainer(for: settings.activeProfileId).mainContext
            let mounted = fixtureOrigin(settings, ctx)
            let owner = try XCTUnwrap(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: mounted))
            let attempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: mounted, origin: owner))
            XCTAssertTrue(settings.savePractice(.init(report: report), owningContext: ctx,
                mountedOrigin: mounted, origin: owner, attempt: attempt))
            defaults.withholdPracticeWrite = true
            XCTAssertNil(settings.savePracticeContinuation(from: quick, expectedReport: report,
                owningContext: ctx, mountedOrigin: mounted, origin: owner, attempt: attempt))
            XCTAssertNil(settings.practiceState.draft)
            XCTAssertEqual(settings.practiceState.report, report)
            defaults.withholdPracticeWrite = false
            let before = defaults.practiceWriteAttempts
            XCTAssertNil(settings.savePracticeContinuation(from: quick, expectedReport: .init(listeningSkipped: true),
                owningContext: ctx, mountedOrigin: mounted, origin: owner, attempt: attempt))
            XCTAssertEqual(defaults.practiceWriteAttempts, before)
            let next = try XCTUnwrap(settings.savePracticeContinuation(from: quick, expectedReport: report,
                owningContext: ctx, mountedOrigin: mounted, origin: owner, attempt: attempt))
            XCTAssertEqual(next.draft.quickPrefixCount, 9)
            XCTAssertEqual(settings.practiceState.draft?.responses, quick.recordedResponses())
            XCTAssertEqual(settings.practiceState.report, report)
            let writes = defaults.practiceWriteAttempts
            XCTAssertNil(settings.savePracticeContinuation(from: quick, expectedReport: report,
                owningContext: ctx, mountedOrigin: mounted, origin: owner, attempt: attempt))
            XCTAssertEqual(defaults.practiceWriteAttempts, writes)
            let replacement = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: mounted, origin: owner))
            XCTAssertNotEqual(replacement, attempt)
            XCTAssertNil(settings.savePracticeContinuation(from: quick, expectedReport: report,
                owningContext: ctx, mountedOrigin: mounted, origin: owner, attempt: attempt))
            XCTAssertEqual(defaults.practiceWriteAttempts, writes)
        }
    }

    @MainActor
    func testLaterAttemptAndReplacedContainerRejectOldCallbacks() throws {
        try withFixture { settings, _ in
            let activeID = settings.activeProfileId
            let ctx = try settings.modelContainer(for: activeID).mainContext
            let other = try XCTUnwrap(settings.addProfile(name: "Other fixture", avatar: "", colorHex: "", switchToNew: false))
            let otherContext = try settings.modelContainer(for: other.id).mainContext
            let owner = try XCTUnwrap(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx)))
            let first = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner))
            let second = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner))
            XCTAssertFalse(settings.savePractice(.init(report: .init()), owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner, attempt: first))
            XCTAssertFalse(settings.savePractice(.init(report: .init()), owningContext: otherContext, mountedOrigin: fixtureOrigin(settings, otherContext), origin: owner, attempt: second))
            settings.endPracticeCheck(attempt: first)
            XCTAssertTrue(settings.ownsPracticeCheck(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner, attempt: second))
            XCTAssertNil(settings.practiceState.report)
        }
    }

    @MainActor
    func testLearnerABASameIDRestoreAndStudyModeABAInvalidateBeforeAnyWrite() throws {
        try withFixture { settings, defaults in
            let firstID = settings.activeProfileId
            let ctx = try settings.modelContainer(for: firstID).mainContext
            let other = try XCTUnwrap(settings.addProfile(name: "Other fixture", avatar: "", colorHex: "", switchToNew: false))
            let owner = try XCTUnwrap(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx)))
            let attempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner))
            let result = PracticeState(report: .init())
            settings.switchProfile(to: other.id)
            XCTAssertFalse(settings.savePractice(result, owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner, attempt: attempt))
            settings.switchProfile(to: firstID)
            XCTAssertFalse(settings.savePractice(result, owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner, attempt: attempt))
            let afterABA = try XCTUnwrap(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx)))
            let restoreAttempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: afterABA))
            let practiceSession = settings.practiceSessionID
            settings.invalidateSavedWordRoutes()
            XCTAssertEqual(settings.practiceSessionID, practiceSession, "Legacy same-ID restore can retire only this route activation")
            XCTAssertFalse(settings.savePractice(result, owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: afterABA, attempt: restoreAttempt))
            let afterRestore = try XCTUnwrap(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx)))
            let studyAttempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: afterRestore))
            settings.studyMode = .tjRu
            XCTAssertNil(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx)))
            settings.studyMode = .tjEn
            XCTAssertFalse(settings.savePractice(result, owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: afterRestore, attempt: studyAttempt))
            XCTAssertNil(settings.practiceState.report)
            XCTAssertNil(defaults.data(forKey: "english_practice_v1_\(firstID)_\(settings.studyMode.rawValue)"))
        }
    }

    @MainActor
    func testWithheldPreferenceWriteKeepsDraftAndAllowsSameOwnerRetry() throws {
        try withFixture { settings, defaults in
            let ctx = try settings.modelContainer(for: settings.activeProfileId).mainContext
            let owner = try XCTUnwrap(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx)))
            let attempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner))
            let draft = PracticeDraft(fingerprint: "test-bank", mode: .full, responses: [])
            XCTAssertTrue(settings.savePractice(.init(draft: draft), owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner, attempt: attempt))
            XCTAssertEqual(settings.practiceState.draft?.fingerprint, draft.fingerprint)

            let report = DiagnosticReport(listeningSkipped: true)
            defaults.withholdPracticeWrite = true
            XCTAssertFalse(settings.savePractice(.init(report: report), owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner, attempt: attempt))
            XCTAssertEqual(settings.practiceState.draft?.fingerprint, draft.fingerprint)
            XCTAssertNil(settings.practiceState.report)

            defaults.withholdPracticeWrite = false
            XCTAssertTrue(settings.savePractice(.init(report: report), owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner, attempt: attempt))
            XCTAssertNil(settings.practiceState.draft)
            XCTAssertEqual(settings.practiceState.report, report)
            XCTAssertTrue(settings.practiceState.report?.listeningGuidance.hasPrefix("Not measured · skipped") == true)
        }
    }

    @MainActor
    func testUnexpectedReplacementAtWritePreservesNewRawDraftAndRetiresOldRetry() throws {
        try withFixture { settings, defaults in
            let profile = settings.activeProfileId
            let ctx = try settings.modelContainer(for: profile).mainContext
            let owner = try XCTUnwrap(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx)))
            let attempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner))
            let old = PracticeState(draft: .init(fingerprint: "old-bank", mode: .quick, responses: []))
            XCTAssertTrue(settings.savePractice(old, owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner, attempt: attempt))

            let key = "english_practice_v1_\(profile)_\(settings.studyMode.rawValue)"
            let replacement = try JSONEncoder().encode(PracticeState(
                draft: .init(fingerprint: "new-bank", mode: .full, responses: [])
            ))
            defaults.unexpectedPracticeBytes = replacement
            let report = PracticeState(report: .init(listeningSkipped: true))
            let oldWriteCount = defaults.practiceWriteAttempts
            XCTAssertFalse(settings.savePractice(report, owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner, attempt: attempt))
            XCTAssertEqual(defaults.practiceWriteAttempts, oldWriteCount + 1)
            XCTAssertEqual(defaults.data(forKey: key), replacement)
            XCTAssertFalse(settings.ownsPracticeCheck(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner, attempt: attempt))
            XCTAssertFalse(settings.savePractice(report, owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner, attempt: attempt))
            XCTAssertEqual(defaults.practiceWriteAttempts, oldWriteCount + 1)
            XCTAssertEqual(defaults.data(forKey: key), replacement)
            let newOwner = try XCTUnwrap(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx)))
            XCTAssertNotEqual(newOwner, owner)
            XCTAssertEqual(settings.currentPracticeCheckState(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: newOwner)?.draft?.fingerprint, "new-bank")
            XCTAssertNil(settings.currentPracticeCheckState(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: newOwner)?.report)
        }
    }

    @MainActor
    func testUnknownPreimageBeforeSaveDeniesWithoutIssuingSet() throws {
        try withFixture { settings, defaults in
            let profile = settings.activeProfileId
            let ctx = try settings.modelContainer(for: profile).mainContext
            let owner = try XCTUnwrap(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx)))
            let attempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner))
            let replacement = try JSONEncoder().encode(PracticeState(
                draft: .init(fingerprint: "arrived-before-write", mode: .quick, responses: [])
            ))
            let key = "english_practice_v1_\(profile)_\(settings.studyMode.rawValue)"
            defaults.injectExternalValue(replacement, forKey: key)
            XCTAssertNil(settings.currentPracticeCheckState(owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner))
            let oldWriteCount = defaults.practiceWriteAttempts
            XCTAssertFalse(settings.savePractice(.init(report: .init()), owningContext: ctx, mountedOrigin: fixtureOrigin(settings, ctx), origin: owner, attempt: attempt))
            XCTAssertEqual(defaults.practiceWriteAttempts, oldWriteCount)
            XCTAssertEqual(defaults.data(forKey: key), replacement)
        }
    }

    @MainActor
    func testMountedOriginContextRoleAndIncarnationABARejectOldOwner() throws {
        try withFixture { settings, defaults in
            let profile = settings.activeProfile
            let container = try settings.modelContainer(for: profile.id)
            let ctx = container.mainContext
            let mounted = fixtureOrigin(settings, ctx)
            let owner = try XCTUnwrap(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: mounted))
            let attempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: mounted, origin: owner))
            let count = defaults.practiceWriteAttempts
            XCTAssertNil(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: nil))
            let sibling = ModelContext(container)
            XCTAssertFalse(settings.savePractice(.init(report: .init()), owningContext: sibling,
                                                  mountedOrigin: mounted, origin: owner, attempt: attempt))
            let anotherSettings = SettingsStore(defaults: defaults)
            XCTAssertNil(anotherSettings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: mounted))
            settings.updateProfile(id: profile.id, name: profile.name, avatar: profile.avatar,
                                   colorHex: profile.colorHex, kind: .child)
            settings.updateProfile(id: profile.id, name: profile.name, avatar: profile.avatar,
                                   colorHex: profile.colorHex, kind: profile.kind)
            XCTAssertNil(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: mounted))
            XCTAssertFalse(settings.savePractice(.init(report: .init()), owningContext: ctx,
                                                  mountedOrigin: fixtureOrigin(settings, ctx), origin: owner, attempt: attempt))
            let newMounted = fixtureOrigin(settings, ctx)
            let newOwner = try XCTUnwrap(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: newMounted))
            let newAttempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: newMounted, origin: newOwner))
            settings.profiles = settings.profiles.map { current in
                guard current.id == profile.id else { return current }
                return LearnerProfile(id: current.id, name: current.name, avatar: current.avatar,
                    colorHex: current.colorHex, kind: current.kind, createdAtMs: current.createdAtMs + 1)
            }
            settings.profiles = settings.profiles.map { $0.id == profile.id ? profile : $0 }
            XCTAssertNil(settings.capturePracticeCheckOrigin(owningContext: ctx, mountedOrigin: newMounted))
            XCTAssertFalse(settings.savePractice(.init(report: .init()), owningContext: ctx,
                                                  mountedOrigin: fixtureOrigin(settings, ctx), origin: newOwner, attempt: newAttempt))
            XCTAssertEqual(defaults.practiceWriteAttempts, count)
        }
    }

    @MainActor
    func testFreshMountRecoversReplacementWithoutWritingAndRetiresOldAttempt() throws {
        try withFixture { settings, defaults in
            let profile = settings.activeProfileId
            let ctx = try settings.modelContainer(for: profile).mainContext
            let mounted = fixtureOrigin(settings, ctx)
            let oldOwner = try XCTUnwrap(prepareFreshFixture(settings, context: ctx, mounted: mounted))
            let oldAttempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: mounted, origin: oldOwner))
            let old = PracticeState(draft: .init(fingerprint: "old-bank", mode: .quick, responses: []))
            XCTAssertTrue(settings.savePractice(old, owningContext: ctx, mountedOrigin: mounted, origin: oldOwner, attempt: oldAttempt))
            let key = "english_practice_v1_\(profile)_\(settings.studyMode.rawValue)"
            let replacement = PracticeState(draft: .init(fingerprint: "fresh-bank", mode: .full, responses: []),
                                            report: .init(listeningSkipped: true))
            let bytes = try JSONEncoder().encode(replacement)
            defaults.injectExternalValue(bytes, forKey: key)
            let count = defaults.practiceWriteAttempts
            XCTAssertNil(settings.currentPracticeCheckState(owningContext: ctx, mountedOrigin: mounted, origin: oldOwner))
            XCTAssertFalse(settings.ownsPracticeCheck(owningContext: ctx, mountedOrigin: mounted, origin: oldOwner, attempt: oldAttempt))
            settings.endPracticeCheck(attempt: oldAttempt) // The invalidated screen closes without a save.
            let freshOwner = try XCTUnwrap(prepareFreshFixture(settings, context: ctx, mounted: mounted))
            XCTAssertNotEqual(freshOwner, oldOwner)
            XCTAssertEqual(settings.currentPracticeCheckState(owningContext: ctx, mountedOrigin: mounted, origin: freshOwner)?.draft?.fingerprint, "fresh-bank")
            XCTAssertEqual(settings.currentPracticeCheckState(owningContext: ctx, mountedOrigin: mounted, origin: freshOwner)?.report, replacement.report)
            XCTAssertEqual(defaults.data(forKey: key), bytes)
            XCTAssertEqual(defaults.practiceWriteAttempts, count)
            let freshAttempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: mounted, origin: freshOwner))
            XCTAssertFalse(settings.savePractice(old, owningContext: ctx, mountedOrigin: mounted, origin: oldOwner, attempt: oldAttempt))
            settings.endPracticeCheck(attempt: oldAttempt)
            XCTAssertTrue(settings.ownsPracticeCheck(owningContext: ctx, mountedOrigin: mounted, origin: freshOwner, attempt: freshAttempt))
            XCTAssertEqual(defaults.data(forKey: key), bytes)
            XCTAssertEqual(defaults.practiceWriteAttempts, count)
        }
    }

    @MainActor
    func testFreshMountMalformedOrWrongOriginCannotRecoverOrOverwrite() throws {
        try withFixture { settings, defaults in
            let profile = settings.activeProfileId
            let ctx = try settings.modelContainer(for: profile).mainContext
            let mounted = fixtureOrigin(settings, ctx)
            let original = try XCTUnwrap(prepareFreshFixture(settings, context: ctx, mounted: mounted))
            let attempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: ctx, mountedOrigin: mounted, origin: original))
            let key = "english_practice_v1_\(profile)_\(settings.studyMode.rawValue)"
            let malformed = Data([0xff, 0x00])
            defaults.injectExternalValue(malformed, forKey: key)
            let count = defaults.practiceWriteAttempts
            let sibling = ModelContext(ctx.container)
            XCTAssertNil(prepareFreshFixture(settings, context: sibling, mounted: nil))
            XCTAssertNil(prepareFreshFixture(settings, context: ctx, mounted: mounted))
            XCTAssertFalse(settings.savePractice(.init(report: .init()), owningContext: ctx, mountedOrigin: mounted,
                                                  origin: original, attempt: attempt))
            XCTAssertEqual(defaults.data(forKey: key), malformed)
            XCTAssertEqual(defaults.practiceWriteAttempts, count)
            XCTAssertNil(settings.practiceState.report)
        }
    }

    @MainActor
    func testLaunchReceiptIsOneShotAndRejectsAttemptABAOrOtherContext() throws {
        try withFixture { settings, defaults in
            let context = try settings.modelContainer(for: settings.activeProfileId).mainContext
            let mounted = fixtureOrigin(settings, context)
            let first = try XCTUnwrap(settings.capturePracticeCheckLaunchReceipt(owningContext: context, mountedOrigin: mounted))
            let retained = try XCTUnwrap(settings.capturePracticeCheckLaunchReceipt(owningContext: context, mountedOrigin: mounted))
            XCTAssertTrue(settings.isCurrentPracticeCheckLaunch(first, owningContext: context, mountedOrigin: mounted))
            let sibling = ModelContext(context.container)
            XCTAssertFalse(settings.isCurrentPracticeCheckLaunch(first, owningContext: sibling, mountedOrigin: mounted))
            XCTAssertNil(settings.prepareFreshPracticeCheckMount(owningContext: sibling, mountedOrigin: mounted, launch: first))
            let owner = try XCTUnwrap(settings.prepareFreshPracticeCheckMount(owningContext: context, mountedOrigin: mounted, launch: first))
            XCTAssertFalse(settings.isCurrentPracticeCheckLaunch(first, owningContext: context, mountedOrigin: mounted))
            XCTAssertFalse(settings.isCurrentPracticeCheckLaunch(retained, owningContext: context, mountedOrigin: mounted))
            XCTAssertNil(settings.prepareFreshPracticeCheckMount(owningContext: context, mountedOrigin: mounted, launch: retained))
            let beforeAttempt = try XCTUnwrap(settings.capturePracticeCheckLaunchReceipt(owningContext: context, mountedOrigin: mounted))
            let attempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: context, mountedOrigin: mounted, origin: owner))
            settings.endPracticeCheck(attempt: attempt)
            XCTAssertNil(settings.practiceCheckAttempt)
            XCTAssertFalse(settings.isCurrentPracticeCheckLaunch(beforeAttempt, owningContext: context, mountedOrigin: mounted),
                           "nil → attempt → nil must not reauthorize an older launch")
            let fresh = try XCTUnwrap(settings.capturePracticeCheckLaunchReceipt(owningContext: context, mountedOrigin: mounted))
            XCTAssertNotNil(settings.prepareFreshPracticeCheckMount(owningContext: context, mountedOrigin: mounted, launch: fresh))
            XCTAssertEqual(defaults.practiceWriteAttempts, 0)
        }
    }

    @MainActor
    func testStaleLaunchCannotRecoverExternalReplacementBeforeFreshRender() throws {
        try withFixture { settings, defaults in
            let context = try settings.modelContainer(for: settings.activeProfileId).mainContext
            let mounted = fixtureOrigin(settings, context)
            let launch = try XCTUnwrap(settings.capturePracticeCheckLaunchReceipt(owningContext: context, mountedOrigin: mounted))
            _ = try XCTUnwrap(settings.prepareFreshPracticeCheckMount(owningContext: context, mountedOrigin: mounted, launch: launch))
            let session = settings.practiceSessionID
            let key = "english_practice_v1_\(settings.activeProfileId)_\(settings.studyMode.rawValue)"
            let replacement = try JSONEncoder().encode(PracticeState(draft: .init(fingerprint: "external", mode: .full, responses: [])))
            defaults.injectExternalValue(replacement, forKey: key)
            XCTAssertNil(settings.prepareFreshPracticeCheckMount(owningContext: context, mountedOrigin: mounted, launch: launch))
            XCTAssertEqual(settings.practiceSessionID, session)
            XCTAssertEqual(defaults.data(forKey: key), replacement)
            let fresh = try XCTUnwrap(settings.capturePracticeCheckLaunchReceipt(owningContext: context, mountedOrigin: mounted))
            let recovered = try XCTUnwrap(settings.prepareFreshPracticeCheckMount(owningContext: context, mountedOrigin: mounted, launch: fresh))
            XCTAssertNotEqual(settings.practiceSessionID, session)
            XCTAssertEqual(settings.currentPracticeCheckState(owningContext: context, mountedOrigin: mounted, origin: recovered)?.draft?.fingerprint, "external")
            XCTAssertEqual(defaults.data(forKey: key), replacement)
            XCTAssertEqual(defaults.practiceWriteAttempts, 0)
        }
    }

    @MainActor
    func testSecondMountRevokesPriorAdmittedLauncherWithoutAnyAttempt() throws {
        try withFixture { settings, defaults in
            let context = try settings.modelContainer(for: settings.activeProfileId).mainContext
            let mounted = fixtureOrigin(settings, context)
            let session = settings.practiceSessionID
            let firstOwner = try XCTUnwrap(prepareFreshFixture(settings, context: context, mounted: mounted))
            XCTAssertNil(settings.practiceCheckAttempt)
            XCTAssertNotNil(settings.currentPracticeCheckState(owningContext: context, mountedOrigin: mounted, origin: firstOwner))
            let secondOwner = try XCTUnwrap(prepareFreshFixture(settings, context: context, mounted: mounted))
            XCTAssertNotEqual(firstOwner, secondOwner)
            XCTAssertEqual(settings.practiceSessionID, session)
            XCTAssertNil(settings.currentPracticeCheckState(owningContext: context, mountedOrigin: mounted, origin: firstOwner))
            XCTAssertNil(settings.beginPracticeCheck(owningContext: context, mountedOrigin: mounted, origin: firstOwner))
            let attempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: context, mountedOrigin: mounted, origin: secondOwner))
            XCTAssertTrue(settings.ownsPracticeCheck(owningContext: context, mountedOrigin: mounted, origin: secondOwner, attempt: attempt))
            XCTAssertEqual(defaults.practiceWriteAttempts, 0)
        }
    }

    @MainActor
    func testSecondMountRevokesActiveAttemptWithoutChangingCommittedDraft() throws {
        try withFixture { settings, defaults in
            let context = try settings.modelContainer(for: settings.activeProfileId).mainContext
            let mounted = fixtureOrigin(settings, context)
            let session = settings.practiceSessionID
            let firstOwner = try XCTUnwrap(prepareFreshFixture(settings, context: context, mounted: mounted))
            let firstAttempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: context, mountedOrigin: mounted, origin: firstOwner))
            let committed = PracticeState(draft: .init(fingerprint: "retained-draft", mode: .full, responses: []))
            XCTAssertTrue(settings.savePractice(committed, owningContext: context, mountedOrigin: mounted, origin: firstOwner, attempt: firstAttempt))
            let key = "english_practice_v1_\(settings.activeProfileId)_\(settings.studyMode.rawValue)"
            let bytes = try XCTUnwrap(defaults.data(forKey: key))
            let count = defaults.practiceWriteAttempts
            let secondOwner = try XCTUnwrap(prepareFreshFixture(settings, context: context, mounted: mounted))
            XCTAssertNotEqual(firstOwner, secondOwner)
            XCTAssertEqual(settings.practiceSessionID, session)
            XCTAssertNil(settings.practiceCheckAttempt)
            XCTAssertNil(settings.beginPracticeCheck(owningContext: context, mountedOrigin: mounted, origin: firstOwner))
            XCTAssertFalse(settings.savePractice(.init(report: .init()), owningContext: context, mountedOrigin: mounted,
                                                  origin: firstOwner, attempt: firstAttempt))
            XCTAssertEqual(settings.currentPracticeCheckState(owningContext: context, mountedOrigin: mounted, origin: secondOwner)?.draft?.fingerprint, "retained-draft")
            XCTAssertEqual(defaults.data(forKey: key), bytes)
            XCTAssertEqual(defaults.practiceWriteAttempts, count)
            let secondAttempt = try XCTUnwrap(settings.beginPracticeCheck(owningContext: context, mountedOrigin: mounted, origin: secondOwner))
            settings.endPracticeCheck(attempt: firstAttempt)
            XCTAssertTrue(settings.ownsPracticeCheck(owningContext: context, mountedOrigin: mounted, origin: secondOwner, attempt: secondAttempt))
            XCTAssertFalse(settings.ownsPracticeCheck(owningContext: context, mountedOrigin: mounted, origin: firstOwner, attempt: firstAttempt))
            XCTAssertEqual(defaults.data(forKey: key), bytes)
            XCTAssertEqual(defaults.practiceWriteAttempts, count)
        }
    }

    @MainActor
    private func prepareFreshFixture(_ settings: SettingsStore, context: ModelContext,
                                     mounted: SavedWordProfileOrigin?) -> SettingsStore.PracticeCheckOrigin? {
        guard let launch = settings.capturePracticeCheckLaunchReceipt(owningContext: context, mountedOrigin: mounted) else { return nil }
        return settings.prepareFreshPracticeCheckMount(owningContext: context, mountedOrigin: mounted, launch: launch)
    }

    @MainActor
    private func fixtureOrigin(_ settings: SettingsStore, _ context: ModelContext) -> SavedWordProfileOrigin {
        .init(profileID: settings.activeProfileId, activation: settings.savedWordActivation,
              containerID: ObjectIdentifier(context.container))
    }

    @MainActor
    private func withFixture(_ body: (SettingsStore, WithholdingDefaults) throws -> Void) throws {
        let suite = "PracticeCheckOwnershipTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(WithholdingDefaults(suiteName: suite))
        let priorLanguage = AppLanguage.current
        let settings = SettingsStore(defaults: defaults)
        defer {
            for id in settings.profiles.map(\.id) where id != LearnerProfile.defaultProfileId {
                _ = settings.deleteProfile(id: id)
            }
            AppLanguage.current = priorLanguage
            defaults.removePersistentDomain(forName: suite)
        }
        settings.studyPlan = .pro // Disposable test defaults only; no entitlement or purchase action.
        _ = try XCTUnwrap(settings.addProfile(name: "Practice fixture", avatar: "", colorHex: ""))
        try body(settings, defaults)
    }
}
