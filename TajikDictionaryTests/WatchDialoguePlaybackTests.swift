import Foundation
import XCTest
@testable import TajikDictionary

final class WatchDialoguePlaybackTests: XCTestCase {
    private final class ContainerToken {}

    private func origin(visit: UUID, profileActivation: UUID, container: ContainerToken,
                        profile: String = "a") -> WatchTranscriptOrigin {
        let lesson = MediaLesson(id: "lesson", seriesId: "series", sequenceNo: 1, kind: "audio", title: "Title",
                                 objective: "Objective", cefrLevel: "A2", durationSec: 9, hlsUrl: nil,
                                 audioOnlyUrl: "synthetic.mp3",
                                 cues: [MediaCue(startMs: 500, endMs: 1500, text: "Cue", tokens: [])],
                                 questions: [])
        return WatchTranscriptOrigin(visit: visit, lesson: lesson, profileID: Array(profile.utf8),
                                     profileCreatedAtMs: 10, profileActivation: profileActivation,
                                     containerID: ObjectIdentifier(container))
    }

    func testPendingOrStoppedPlaybackCannotBecomeCompletionWithoutExactDelegate() {
        typealias Decision = WatchBundledPlaybackDecision
        func decide(preparing: Bool = false, playing: Bool = false, error: Bool = false,
                    finished: Bool = false, timeout: Bool = false) -> Decision {
            .resolve(isPreparing: preparing, isPlaying: playing, hasError: error,
                     confirmedNaturalCompletion: finished, positionMs: 0, endMs: nil, preparationTimedOut: timeout)
        }
        XCTAssertEqual(decide(preparing: true), .preparing)
        XCTAssertEqual(decide(preparing: true, timeout: true), .unavailable)
        XCTAssertEqual(decide(preparing: true, error: true), .unavailable)
        XCTAssertEqual(decide(preparing: true, playing: true), .unavailable)
        XCTAssertEqual(decide(playing: true), .playing)
        XCTAssertEqual(decide(error: true, finished: true), .unavailable)
        XCTAssertEqual(decide(), .unavailable)
        XCTAssertEqual(decide(finished: true), .finished)
        XCTAssertEqual(decide(playing: true, finished: true), .unavailable)
        XCTAssertEqual(decide(playing: true, timeout: true), .playing)
    }

    func testSingleCueStopsAtOrAfterExactEndPositionOnlyAfterPreparation() {
        typealias Decision = WatchBundledPlaybackDecision
        func decide(preparing: Bool = false, playing: Bool = true, position: Int) -> Decision {
            .resolve(isPreparing: preparing, isPlaying: playing, hasError: false,
                     confirmedNaturalCompletion: false, positionMs: position, endMs: 1500, preparationTimedOut: false)
        }
        XCTAssertEqual(decide(preparing: true, playing: false, position: 0), .preparing)
        XCTAssertEqual(decide(position: 500), .playing)
        XCTAssertEqual(decide(position: 1499), .playing)
        XCTAssertEqual(decide(position: 1500), .finished)
        XCTAssertEqual(decide(position: 1700), .finished)
        XCTAssertEqual(Decision.resolve(isPreparing: false, isPlaying: false, hasError: false,
                                        confirmedNaturalCompletion: true, positionMs: 0, endMs: 1500,
                                        preparationTimedOut: false), .unavailable)
    }

    func testExactGenerationAndOriginAreRequiredForActivationAndCleanupAuthority() {
        let container = ContainerToken()
        let replacementContainer = ContainerToken()
        let visit = UUID()
        let activation = UUID()
        let mounted = origin(visit: visit, profileActivation: activation, container: container)
        let first = WatchDialogueRequest(id: UUID(), origin: mounted, endMs: 1500)
        let replacement = WatchDialogueRequest(id: UUID(), origin: mounted, endMs: nil)
        XCTAssertTrue(first.owns(activeID: first.id, currentOrigin: mounted))
        XCTAssertFalse(first.owns(activeID: nil, currentOrigin: mounted))
        XCTAssertFalse(first.owns(activeID: replacement.id, currentOrigin: mounted))
        XCTAssertFalse(first.owns(activeID: first.id, currentOrigin: nil))
        XCTAssertFalse(first.owns(activeID: first.id, currentOrigin:
            origin(visit: UUID(), profileActivation: activation, container: container)))
        XCTAssertFalse(first.owns(activeID: first.id, currentOrigin:
            origin(visit: visit, profileActivation: UUID(), container: container)))
        XCTAssertFalse(first.owns(activeID: first.id, currentOrigin:
            origin(visit: visit, profileActivation: activation, container: replacementContainer)))
        XCTAssertFalse(first.owns(activeID: first.id, currentOrigin:
            origin(visit: visit, profileActivation: activation, container: container, profile: "b")))
        XCTAssertTrue(replacement.owns(activeID: replacement.id, currentOrigin: mounted))
    }

    func testDeferredSpeechDeniesStaleOwnerAndFailedActivationBeforeSubmission() {
        XCTAssertNil(DeferredSpeechAdmission.denial(tokenMatches: true, ownerCurrent: true,
                                                    activationSucceeded: true, voiceAvailable: true))
        XCTAssertEqual(DeferredSpeechAdmission.denial(tokenMatches: false, ownerCurrent: true,
                                                      activationSucceeded: true, voiceAvailable: true), .revoked)
        XCTAssertEqual(DeferredSpeechAdmission.denial(tokenMatches: true, ownerCurrent: false,
                                                      activationSucceeded: true, voiceAvailable: true), .revoked)
        XCTAssertEqual(DeferredSpeechAdmission.denial(tokenMatches: true, ownerCurrent: true,
                                                      activationSucceeded: false, voiceAvailable: true), .unavailable)
        XCTAssertEqual(DeferredSpeechAdmission.denial(tokenMatches: true, ownerCurrent: true,
                                                      activationSucceeded: true, voiceAvailable: false), .unavailable)
        XCTAssertEqual(DeferredSpeechAdmission.denial(tokenMatches: false, ownerCurrent: false,
                                                      activationSucceeded: false, voiceAvailable: false), .revoked)
    }

    func testReadAloudTicketRejectsSameLessonReplacementCueVisitAndOwner() {
        let container = ContainerToken()
        let visit = UUID()
        let activation = UUID()
        let mounted = origin(visit: visit, profileActivation: activation, container: container)
        let request = WatchDialogueRequest(id: UUID(), origin: mounted, endMs: nil)
        let first = WatchReadAloudTicket(request: request, cueID: UUID())
        let next = WatchReadAloudTicket(request: request, cueID: UUID())
        XCTAssertTrue(first.owns(activeID: request.id, activeCueID: first.cueID, currentOrigin: mounted))
        XCTAssertFalse(first.owns(activeID: request.id, activeCueID: next.cueID, currentOrigin: mounted))
        XCTAssertFalse(first.owns(activeID: request.id, activeCueID: nil, currentOrigin: mounted))
        XCTAssertFalse(first.owns(activeID: nil, activeCueID: first.cueID, currentOrigin: mounted))
        XCTAssertFalse(first.owns(activeID: UUID(), activeCueID: first.cueID, currentOrigin: mounted))
        XCTAssertFalse(first.owns(activeID: request.id, activeCueID: first.cueID, currentOrigin:
            origin(visit: UUID(), profileActivation: activation, container: container)))
        XCTAssertFalse(first.owns(activeID: request.id, activeCueID: first.cueID, currentOrigin:
            origin(visit: visit, profileActivation: UUID(), container: container)))
        XCTAssertTrue(next.owns(activeID: request.id, activeCueID: next.cueID, currentOrigin: mounted))
    }
    func testNativePollRequiresMonotonicPositionAndBoundsStalls() {
        var fence = WatchNativePlaybackFence(startMs: 100, endMs: nil, maximumElapsedMs: 15000)
        func observe(_ elapsed: Int, _ position: Int?, native: Bool = true) -> WatchBundledPlaybackDecision {
            fence.observe(elapsedMs: elapsed, preparing: false, acceptedStart: true, nativePlaying: native,
                          failed: false, confirmedFinish: false, positionMs: position, durationMs: 2000)
        }
        XCTAssertEqual(observe(100, 100), .playing)
        XCTAssertEqual(observe(300, 200), .playing)
        XCTAssertEqual(observe(2000, 200), .playing)
        XCTAssertEqual(observe(2301, 200), .unavailable)
        XCTAssertEqual(observe(2400, 199), .unavailable)
        XCTAssertEqual(observe(2500, nil), .unavailable)
    }

    func testNativeTerminalGraceNeverClaimsOngoingAudioOrInventsFinish() {
        var fence = WatchNativePlaybackFence(startMs: 0, endMs: nil, maximumElapsedMs: 15000)
        XCTAssertEqual(fence.observe(elapsedMs: 100, preparing: false, acceptedStart: true, nativePlaying: true,
                                     failed: false, confirmedFinish: false, positionMs: 100, durationMs: 1000), .playing)
        XCTAssertEqual(fence.observe(elapsedMs: 200, preparing: false, acceptedStart: true, nativePlaying: false,
                                     failed: false, confirmedFinish: false, positionMs: 100, durationMs: 1000), .awaitingTerminal)
        XCTAssertEqual(fence.observe(elapsedMs: 701, preparing: false, acceptedStart: true, nativePlaying: false,
                                     failed: false, confirmedFinish: false, positionMs: 100, durationMs: 1000), .unavailable)
        var completed = WatchNativePlaybackFence(startMs: 0, endMs: nil, maximumElapsedMs: 15000)
        XCTAssertEqual(completed.observe(elapsedMs: 200, preparing: false, acceptedStart: false, nativePlaying: false,
                                         failed: false, confirmedFinish: true, positionMs: nil, durationMs: nil), .finished)
        var cue = WatchNativePlaybackFence(startMs: 0, endMs: 1000, maximumElapsedMs: 15000)
        XCTAssertEqual(cue.observe(elapsedMs: 200, preparing: false, acceptedStart: false, nativePlaying: false,
                                   failed: false, confirmedFinish: true, positionMs: nil, durationMs: nil), .unavailable)
    }
    func testExpiredTerminalGraceCannotReviveOrAcceptLateDelegateCompletion() {
        func pendingTerminal() -> WatchNativePlaybackFence {
            var fence = WatchNativePlaybackFence(startMs: 0, endMs: nil, maximumElapsedMs: 15000)
            XCTAssertEqual(fence.observe(elapsedMs: 100, preparing: false, acceptedStart: true, nativePlaying: true,
                                         failed: false, confirmedFinish: false, positionMs: 100, durationMs: 2000), .playing)
            XCTAssertEqual(fence.observe(elapsedMs: 200, preparing: false, acceptedStart: true, nativePlaying: false,
                                         failed: false, confirmedFinish: false, positionMs: 100, durationMs: 2000), .awaitingTerminal)
            return fence
        }
        var lateResume = pendingTerminal()
        XCTAssertEqual(lateResume.observe(elapsedMs: 701, preparing: false, acceptedStart: true, nativePlaying: true,
                                          failed: false, confirmedFinish: false, positionMs: 200, durationMs: 2000), .unavailable)
        var lateEnd = pendingTerminal()
        XCTAssertEqual(lateEnd.observe(elapsedMs: 701, preparing: false, acceptedStart: false, nativePlaying: false,
                                       failed: false, confirmedFinish: true, positionMs: nil, durationMs: nil), .unavailable)
        var justInTime = pendingTerminal()
        XCTAssertEqual(justInTime.observe(elapsedMs: 700, preparing: false, acceptedStart: false, nativePlaying: false,
                                          failed: false, confirmedFinish: true, positionMs: nil, durationMs: nil), .finished)
    }
}
