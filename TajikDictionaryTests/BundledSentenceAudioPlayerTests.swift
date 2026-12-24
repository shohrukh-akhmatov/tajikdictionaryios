import Foundation
import AVFoundation
import XCTest
@testable import TajikDictionary

@MainActor
final class BundledSentenceAudioPlayerTests: XCTestCase {
    @MainActor
    private final class FakePlayer: BundledSentencePlayback {
        var currentTime: TimeInterval = 0
        var duration: TimeInterval = 2
        var isPlaying = false
        var enableRate = false
        var rate: Float = 1
        var prepareResult = true
        var playResult = true
        private(set) var starts = 0
        private(set) var stops = 0
        var onPrepare: @MainActor () -> Void = {}
        var onPlay: @MainActor () -> Void = {}

        func prepareToPlay() -> Bool { onPrepare(); return prepareResult }
        func play() -> Bool { starts += 1; onPlay(); isPlaying = playResult; return playResult }
        func stop() { stops += 1; isPlaying = false }
    }

    @MainActor
    private final class Harness {
        typealias Ready = @MainActor (Error?) -> Void
        let a = URL(fileURLWithPath: "/synthetic-a.mp3")
        let b = URL(fileURLWithPath: "/synthetic-b.mp3")
        var callbacks: [Ready] = []
        var players: [FakePlayer] = []
        var requestedURLs: [URL] = []
        var configure: @MainActor (FakePlayer) -> Void = { _ in }
        var throwOnMake = false
        lazy var subject = BundledSentenceAudioPlayer(
            resolveAsset: { [unowned self] filename in
                switch filename { case "A": a; case "B": b; default: nil }
            },
            activateSession: { [unowned self] ready in callbacks.append(ready) },
            makePlayer: { [unowned self] url, _ in
                requestedURLs.append(url)
                if throwOnMake { throw NSError(domain: "SyntheticAudio", code: 1) }
                let player = FakePlayer()
                configure(player)
                players.append(player)
                return player
            }
        )

        func complete(_ index: Int, error: Error? = nil) {
            callbacks[index](error)
        }
    }

    func testMissingSecondAssetStopsFirstAndInvalidatesPendingActivation() {
        let h = Harness()
        h.subject.play(filename: "A")
        XCTAssertTrue(h.subject.isPreparing)
        XCTAssertFalse(h.subject.isPlaying)
        XCTAssertNil(h.subject.loadedFilename)
        h.complete(0)
        XCTAssertTrue(h.subject.isPlaying)
        XCTAssertEqual(h.subject.loadedFilename, "A")
        let a = h.players[0]

        h.subject.play(filename: "missing")
        XCTAssertEqual(a.stops, 1)
        XCTAssertFalse(h.subject.isPlaying)
        XCTAssertFalse(h.subject.isPreparing)
        XCTAssertNil(h.subject.loadedFilename)
        XCTAssertEqual(h.subject.currentTimeMs, 0)
        XCTAssertNotNil(h.subject.loadError)
        h.subject.seekAndPlay(filename: "missing", startMs: 100)
        XCTAssertFalse(h.subject.isPlaying)
        XCTAssertEqual(h.requestedURLs, [h.a])
        XCTAssertEqual(h.subject.replayCount, 1)

        h.subject.play(filename: "A")
        XCTAssertTrue(h.subject.isPreparing)
        h.subject.play(filename: "missing")
        h.complete(1)
        XCTAssertEqual(h.requestedURLs, [h.a])
        XCTAssertFalse(h.subject.isPlaying)
        XCTAssertNil(h.subject.loadedFilename)
        XCTAssertNotNil(h.subject.loadError)
    }

    func testNewestSeekUsesItsOwnPlayerAndIgnoresOldAndDuplicateCallbacks() {
        let h = Harness()
        h.subject.play(filename: "A")
        h.subject.seekAndPlay(filename: "B", startMs: 500, rate: 0.75)
        h.complete(1)
        XCTAssertEqual(h.requestedURLs, [h.b])
        XCTAssertEqual(h.subject.loadedFilename, "B")
        XCTAssertEqual(h.subject.currentTimeMs, 500)
        XCTAssertEqual(h.players[0].rate, 0.75)
        XCTAssertEqual(h.subject.replayCount, 1)

        h.complete(0, error: NSError(domain: "Stale", code: 1))
        h.complete(1)
        XCTAssertTrue(h.subject.isPlaying)
        XCTAssertNil(h.subject.loadError)
        XCTAssertEqual(h.subject.loadedFilename, "B")
        XCTAssertEqual(h.subject.replayCount, 1)
        XCTAssertEqual(h.players.count, 1)

        let old = h.players[0]
        h.subject.seekAndPlay(filename: "B", startMs: 1000)
        XCTAssertEqual(old.stops, 1)
        XCTAssertTrue(h.subject.isPreparing)
        h.subject.setRate(1.5)
        h.complete(2)
        XCTAssertEqual(h.requestedURLs, [h.b, h.b])
        XCTAssertEqual(h.players[1].rate, 1.5)
        XCTAssertEqual(h.subject.currentTimeMs, 1000)
        XCTAssertEqual(h.subject.replayCount, 2)
    }

    func testInvalidSeekPreparePlayAndFactoryFailuresNeverClaimSuccess() {
        let h = Harness()
        h.subject.play(filename: "A", startMs: -1)
        XCTAssertNotNil(h.subject.loadError)
        XCTAssertTrue(h.callbacks.isEmpty)

        h.subject.seekAndPlay(filename: "A", startMs: 2000)
        h.complete(0)
        XCTAssertFalse(h.subject.isPlaying)
        XCTAssertNil(h.subject.loadedFilename)
        XCTAssertEqual(h.players[0].starts, 0)
        XCTAssertNotNil(h.subject.loadError)

        h.configure = { $0.prepareResult = false }
        h.subject.play(filename: "A")
        h.complete(1)
        XCTAssertEqual(h.players[1].starts, 0)
        XCTAssertFalse(h.subject.isPlaying)
        XCTAssertNotNil(h.subject.loadError)

        h.configure = { $0.playResult = false }
        h.subject.play(filename: "A")
        h.complete(2)
        XCTAssertEqual(h.players[2].starts, 1)
        XCTAssertEqual(h.players[2].stops, 1)
        XCTAssertFalse(h.subject.isPlaying)
        XCTAssertNil(h.subject.loadedFilename)
        XCTAssertNotNil(h.subject.loadError)

        h.throwOnMake = true
        h.subject.play(filename: "A")
        h.complete(3)
        XCTAssertFalse(h.subject.isPlaying)
        XCTAssertFalse(h.subject.isPreparing)
        XCTAssertNil(h.subject.loadedFilename)
        XCTAssertEqual(h.subject.replayCount, 0)
        XCTAssertNotNil(h.subject.loadError)
    }

    func testRevokedCallerCannotStartAfterDeferredActivationOrDuringPreparation() {
        let h = Harness()
        var admitted = true
        h.subject.seekAndPlay(filename: "A", startMs: 100, admit: { admitted })
        admitted = false
        h.complete(0)
        XCTAssertFalse(h.subject.isPreparing)
        XCTAssertFalse(h.subject.isPlaying)
        XCTAssertTrue(h.players.isEmpty)
        XCTAssertEqual(h.subject.replayCount, 0)

        admitted = true
        h.configure = { $0.onPrepare = { admitted = false } }
        h.subject.seekAndPlay(filename: "A", startMs: 100, admit: { admitted })
        h.complete(1)
        XCTAssertEqual(h.players[0].starts, 0)
        XCTAssertEqual(h.players[0].stops, 1)
        XCTAssertFalse(h.subject.isPlaying)
        XCTAssertNil(h.subject.loadedFilename)
        XCTAssertEqual(h.subject.replayCount, 0)

        admitted = true
        h.configure = { $0.onPlay = { admitted = false } }
        h.subject.seekAndPlay(filename: "B", startMs: 100, admit: { admitted })
        h.complete(2)
        XCTAssertEqual(h.players[1].starts, 1)
        XCTAssertEqual(h.players[1].stops, 1)
        XCTAssertFalse(h.subject.isPlaying)
        XCTAssertNil(h.subject.loadedFilename)
        XCTAssertEqual(h.subject.replayCount, 0)
    }

    func testActivationFailureAndExplicitStopRejectDelayedPlayback() {
        let h = Harness()
        h.subject.play(filename: "A")
        h.complete(0, error: NSError(domain: "Activation", code: 1))
        XCTAssertFalse(h.subject.isPreparing)
        XCTAssertFalse(h.subject.isPlaying)
        XCTAssertNil(h.subject.loadedFilename)
        XCTAssertNotNil(h.subject.loadError)
        XCTAssertTrue(h.players.isEmpty)

        h.subject.play(filename: "A")
        XCTAssertTrue(h.subject.isPreparing)
        h.subject.stop()
        h.complete(1)
        XCTAssertFalse(h.subject.isPreparing)
        XCTAssertFalse(h.subject.isPlaying)
        XCTAssertNil(h.subject.loadedFilename)
        XCTAssertTrue(h.players.isEmpty)
        XCTAssertEqual(h.subject.replayCount, 0)
    }
    func testOnlyExactNativePlayerSuccessCanProveNaturalCompletion() {
        let h = Harness()
        h.subject.play(filename: "A")
        h.complete(0)
        let old = h.players[0]
        XCTAssertFalse(h.subject.didFinishSuccessfully)
        h.subject.play(filename: "B")
        h.complete(1)
        h.subject.finishPlayback(old, successfully: true)
        XCTAssertFalse(h.subject.didFinishSuccessfully)
        XCTAssertTrue(h.subject.isPlaying)
        h.subject.finishPlayback(h.players[1], successfully: false)
        XCTAssertFalse(h.subject.didFinishSuccessfully)
        XCTAssertNotNil(h.subject.loadError)
        h.subject.play(filename: "A")
        h.complete(2)
        h.subject.finishPlayback(h.players[2], successfully: true)
        XCTAssertTrue(h.subject.didFinishSuccessfully)
        XCTAssertFalse(h.subject.isPlaying)
        h.subject.stop()
        XCTAssertFalse(h.subject.didFinishSuccessfully)
        h.subject.play(filename: "B")
        h.complete(3)
        h.subject.finishPlayback(h.players[3], successfully: true)
        XCTAssertTrue(h.subject.didFinishSuccessfully)
        h.subject.play(filename: "A")
        XCTAssertFalse(h.subject.didFinishSuccessfully)
    }
    func testNativeObservationDoesNotInheritAcceptedStartLatchOrInventPosition() {
        let h = Harness()
        h.subject.play(filename: "A")
        h.complete(0)
        let player = h.players[0]
        XCTAssertTrue(h.subject.isPlaying)
        XCTAssertTrue(h.subject.nativeIsPlaying)
        XCTAssertEqual(h.subject.nativeDurationMs, 2000)
        player.isPlaying = false
        XCTAssertTrue(h.subject.isPlaying) // accepted start is not actual ongoing audio
        XCTAssertFalse(h.subject.nativeIsPlaying)
        player.currentTime = .nan
        XCTAssertNil(h.subject.nativePositionMs)
        player.currentTime = 0.5
        XCTAssertEqual(h.subject.nativePositionMs, 500)
        h.subject.stop()
        XCTAssertFalse(h.subject.nativeIsPlaying)
        XCTAssertNil(h.subject.nativePositionMs)
    }

    func testDeferredNativeStartPermitCannotBeRevivedByLaterRequest() {
        let old = BundledAudioStartPermit()
        XCTAssertTrue(old.isCurrent())
        old.revoke() // Old background prepare may still return.
        let successor = BundledAudioStartPermit()
        XCTAssertTrue(successor.isCurrent())
        XCTAssertFalse(old.isCurrent())
        var starts = 0
        XCTAssertNil(old.startOnce { starts += 1; return true })
        XCTAssertEqual(starts, 0) // Revocation wins before actual start.
        XCTAssertEqual(successor.startOnce { starts += 1; return true }, true)
        XCTAssertNil(successor.startOnce { starts += 1; return true })
        XCTAssertEqual(starts, 1) // Duplicate native dispatch cannot start twice.
        successor.revoke()
        XCTAssertFalse(successor.isCurrent())
        XCTAssertNil(successor.startOnce { starts += 1; return true })
        XCTAssertEqual(starts, 1)
    }

    func testDeferredNativeRevocationLinearizesWithPreparedStart() {
        let permit = BundledAudioStartPermit()
        let inActualStart = DispatchSemaphore(value: 0)
        let allowReturn = DispatchSemaphore(value: 0)
        let revokeRequested = DispatchSemaphore(value: 0)
        let revokeReturned = DispatchSemaphore(value: 0)
        let startReturned = DispatchSemaphore(value: 0)
        defer { allowReturn.signal() }

        // Synthetic native start boundary only: no audio or device is needed.
        DispatchQueue.global().async {
            _ = permit.startOnce {
                inActualStart.signal()
                _ = allowReturn.wait(timeout: .now() + 2)
                return true
            }
            startReturned.signal()
        }
        XCTAssertEqual(inActualStart.wait(timeout: .now() + 2), .success)
        DispatchQueue.global().async {
            revokeRequested.signal()
            permit.revoke()
            revokeReturned.signal()
        }
        XCTAssertEqual(revokeRequested.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(revokeReturned.wait(timeout: .now() + 0.05), .timedOut)
        allowReturn.signal()
        XCTAssertEqual(startReturned.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(revokeReturned.wait(timeout: .now() + 2), .success)
        XCTAssertFalse(permit.isCurrent())
        XCTAssertNil(permit.startOnce { true })
    }

    func testDeferredNativeCompletionWaitsForExactAcceptedStartAndCancels() {
        nonisolated final class Events: @unchecked Sendable {
            private let lock = NSLock()
            private var events: [BundledAudioTerminalEvent] = []
            func record(_ event: BundledAudioTerminalEvent) { lock.withLock { events.append(event) } }
            func snapshot() -> [BundledAudioTerminalEvent] { lock.withLock { events } }
        }
        let output = Events()
        let early = BundledAudioNativeRelay { output.record($0) }
        early.emit(.finished(true))
        XCTAssertEqual(output.snapshot(), [])
        early.accept()
        early.accept()
        early.emit(.finished(false))
        XCTAssertEqual(output.snapshot(), [.finished(true)])

        let cancelled = BundledAudioNativeRelay { output.record($0) }
        cancelled.emit(.finished(true))
        cancelled.cancel()
        cancelled.accept()
        cancelled.emit(.decodeFailed("stale"))
        XCTAssertEqual(output.snapshot(), [.finished(true)])
    }

    func testOnFailureFiresForSyncAndAsyncErrorsButNotStaleOrRevokedRequests() {
        let h = Harness()
        var failures = 0

        // Synchronous missing-asset failure fires callback.
        h.subject.play(filename: "missing", onFailure: { failures += 1 })
        XCTAssertEqual(failures, 1)

        // Asynchronous session activation failure fires callback.
        h.subject.play(filename: "A", onFailure: { failures += 1 })
        h.complete(0, error: NSError(domain: "Session", code: 2))
        XCTAssertEqual(failures, 2)

        // Asynchronous prepare failure fires callback.
        h.configure = { $0.prepareResult = false }
        h.subject.play(filename: "A", onFailure: { failures += 1 })
        h.complete(1)
        XCTAssertEqual(failures, 3)

        // Superseded / revoked request does NOT fire callback.
        h.configure = { _ in }
        h.subject.play(filename: "A", onFailure: { failures += 1 })
        h.subject.play(filename: "B", onFailure: { failures += 1 })
        h.complete(2, error: NSError(domain: "Stale", code: 9))
        XCTAssertEqual(failures, 3)
        h.complete(3)
        XCTAssertEqual(failures, 3)
        XCTAssertTrue(h.subject.isPlaying)

        // Revoked admit closure does NOT fire failure callback.
        @MainActor final class Gate { var allowed = true }
        let gate = Gate()
        h.subject.play(filename: "A", admit: { gate.allowed }, onFailure: { failures += 1 })
        gate.allowed = false
        h.complete(4, error: NSError(domain: "Revoked", code: 3))
        XCTAssertEqual(failures, 3)
    }
}
