import Foundation
import XCTest
@testable import TajikDictionary

final class WatchListenFirstPresentationTests: XCTestCase {
    private final class ContainerToken {}

    private func makeLesson(id: String = "lesson", audio: String = "offline.mp3", text: String = "Scripted cue") -> MediaLesson {
        MediaLesson(id: id, seriesId: "series", sequenceNo: 1, kind: "audio", title: "Title",
                    objective: "Objective", cefrLevel: "A2", durationSec: 9, hlsUrl: nil, audioOnlyUrl: audio,
                    cues: [MediaCue(startMs: 0, endMs: 5000, text: text, tokens: [])], questions: [])
    }

    func testNormalTranscriptNeedsAConfirmedOwnerAndListenFirstNeedsExplicitReveal() {
        var state = WatchListenFirstPresentation()
        let container = ContainerToken()
        let origin = WatchTranscriptOrigin(visit: UUID(), lesson: makeLesson(), profileID: Array("a".utf8),
                                           profileCreatedAtMs: 10, profileActivation: UUID(),
                                           containerID: ObjectIdentifier(container))
        XCTAssertFalse(state.showsTranscript(for: nil))
        XCTAssertFalse(state.showsTranscript(for: origin))
        XCTAssertTrue(state.adopt(origin))
        let ordinary = state.revision
        XCTAssertFalse(state.showsTranscript(for: nil))
        XCTAssertTrue(state.showsTranscript(for: origin))
        state.setEnabled(true, from: nil, revision: ordinary, current: origin)
        XCTAssertFalse(state.isEnabled(for: origin))

        state.setEnabled(true, from: origin, revision: ordinary, current: origin)
        XCTAssertTrue(state.isEnabled(for: origin))
        XCTAssertFalse(state.showsTranscript(for: origin))
        XCTAssertFalse(state.showsTranscript(for: nil))
        state.setRevealed(true, from: origin, revision: ordinary, current: origin)
        XCTAssertFalse(state.showsTranscript(for: origin))

        state.setRevealed(true, from: origin, revision: state.revision, current: origin)
        XCTAssertTrue(state.showsTranscript(for: origin))
        state.setRevealed(false, from: origin, revision: state.revision, current: origin)
        XCTAssertFalse(state.showsTranscript(for: origin))
    }

    func testDifferentMediaLessonVisitLearnerAndSameIDRestoreCannotCarryReveal() {
        var state = WatchListenFirstPresentation()
        let container = ContainerToken()
        let anotherContainer = ContainerToken()
        let visit = UUID()
        let activation = UUID()
        func scoped(_ lesson: MediaLesson, visit: UUID, profile: String = "same", birth: Int64 = 10,
                    activation: UUID, container: ContainerToken) -> WatchTranscriptOrigin {
            WatchTranscriptOrigin(visit: visit, lesson: lesson, profileID: Array(profile.utf8), profileCreatedAtMs: birth,
                                  profileActivation: activation, containerID: ObjectIdentifier(container))
        }
        let lesson = makeLesson()
        let origin = scoped(lesson, visit: visit, activation: activation, container: container)
        XCTAssertTrue(state.adopt(origin))
        state.setEnabled(true, from: origin, revision: state.revision, current: origin)
        state.setRevealed(true, from: origin, revision: state.revision, current: origin)
        XCTAssertTrue(state.showsTranscript(for: origin))

        let newScopes = [
            scoped(lesson, visit: UUID(), activation: activation, container: container),
            scoped(makeLesson(id: "other"), visit: visit, activation: activation, container: container),
            scoped(makeLesson(audio: "other.mp3"), visit: visit, activation: activation, container: container),
            scoped(makeLesson(text: "Changed cue"), visit: visit, activation: activation, container: container),
            scoped(lesson, visit: visit, profile: "other", activation: activation, container: container),
            scoped(lesson, visit: visit, birth: 20, activation: activation, container: container),
            scoped(lesson, visit: visit, activation: UUID(), container: container),
            scoped(lesson, visit: visit, activation: activation, container: anotherContainer),
        ]
        for scope in newScopes {
            var next = state
            let oldRevision = next.revision
            XCTAssertFalse(next.showsTranscript(for: scope))
            XCTAssertFalse(next.ownsAction(from: origin, revision: oldRevision, current: scope))
            XCTAssertTrue(next.adopt(scope))
            XCTAssertTrue(next.showsTranscript(for: scope))
            XCTAssertFalse(next.isEnabled(for: scope))
            XCTAssertFalse(next.ownsAction(from: origin, revision: oldRevision, current: scope))
            XCTAssertFalse(next.showsTranscript(for: origin))
        }
        XCTAssertFalse(state.showsTranscript(for: nil))
    }

    func testUnknownOwnerAndABARequireReadmissionBeforeAnyCueReturns() {
        let container = ContainerToken()
        let origin = WatchTranscriptOrigin(visit: UUID(), lesson: makeLesson(), profileID: Array("a".utf8),
                                           profileCreatedAtMs: 10, profileActivation: UUID(),
                                           containerID: ObjectIdentifier(container))
        var state = WatchListenFirstPresentation()
        XCTAssertTrue(state.adopt(origin))
        state.setEnabled(true, from: origin, revision: state.revision, current: origin)
        let firstReveal = state.revision
        state.setRevealed(true, from: origin, revision: firstReveal, current: origin)
        let lookupRevision = state.revision
        XCTAssertFalse(state.showsTranscript(for: nil))
        XCTAssertTrue(state.adopt(nil))
        XCTAssertFalse(state.showsTranscript(for: origin))
        XCTAssertFalse(state.ownsAction(from: origin, revision: lookupRevision, current: origin))

        XCTAssertTrue(state.adopt(origin))
        XCTAssertTrue(state.showsTranscript(for: origin))
        XCTAssertFalse(state.isEnabled(for: origin))
        XCTAssertFalse(state.ownsAction(from: origin, revision: lookupRevision, current: origin))
        state.setEnabled(true, from: origin, revision: state.revision, current: origin)
        XCTAssertFalse(state.showsTranscript(for: origin))
        state.setRevealed(true, from: origin, revision: firstReveal, current: origin)
        XCTAssertFalse(state.showsTranscript(for: origin))
    }

    func testLookupDismissalOnlyClearsTheExactCurrentPresentation() {
        let container = ContainerToken()
        let origin = WatchTranscriptOrigin(visit: UUID(), lesson: makeLesson(), profileID: Array("a".utf8),
                                           profileCreatedAtMs: 10, profileActivation: UUID(),
                                           containerID: ObjectIdentifier(container))
        var state = WatchListenFirstPresentation()
        XCTAssertTrue(state.adopt(origin))
        let old = UUID()
        let new = UUID()
        let revision = state.revision
        XCTAssertTrue(state.ownsLookupDismissal(id: old, selectedID: old, from: origin, revision: revision, current: origin))
        XCTAssertFalse(state.ownsLookupDismissal(id: old, selectedID: new, from: origin, revision: revision, current: origin))
        XCTAssertFalse(state.ownsLookupDismissal(id: nil, selectedID: nil, from: origin, revision: revision, current: origin))
        state.setEnabled(true, from: origin, revision: revision, current: origin)
        XCTAssertFalse(state.ownsLookupDismissal(id: old, selectedID: old, from: origin, revision: revision, current: origin))
        XCTAssertFalse(state.ownsLookupDismissal(id: new, selectedID: new, from: origin, revision: state.revision, current: nil))
    }
}
