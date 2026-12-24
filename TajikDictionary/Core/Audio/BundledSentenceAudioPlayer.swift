import Foundation
import AVFoundation
import SwiftUI

// Keep the playback and activation boundary injectable. Tests never need an
// actual audio route, device, or AVAudioPlayer to exercise failure/reordering.
@MainActor
protocol BundledSentencePlayback: AnyObject {
    var currentTime: TimeInterval { get set }
    var duration: TimeInterval { get }
    var isPlaying: Bool { get }
    var enableRate: Bool { get set }
    var rate: Float { get set }
    func prepareToPlay() -> Bool
    func play() -> Bool
    func stop()
}

extension AVAudioPlayer: BundledSentencePlayback {}

private struct BundledAudioUncheckedBox<Value>: @unchecked Sendable {
    let value: Value
}

/// The queue never starts a revoked request, including while native
/// preparation is still in flight and the main actor has no player yet.
nonisolated final class BundledAudioStartPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var current = true
    private var didGrantStart = false

    /// Linearize revocation with only the already-prepared native start.
    /// Never hold this lock during player creation, preparation, or a queue hop.
    /// Main revocation can briefly wait for the native play call itself.
    func startOnce(_ operation: () -> Bool) -> Bool? {
        lock.withLock {
            guard current, !didGrantStart else { return nil }
            didGrantStart = true
            return operation()
        }
    }

    func isCurrent() -> Bool { lock.withLock { current } }
    func revoke() { lock.withLock { current = false } }
}

nonisolated enum BundledAudioTerminalEvent: Sendable, Equatable {
    case finished(Bool)
    case decodeFailed(String)
}

/// A very short clip can complete before its accepted-start callback reaches
/// the main actor. Buffer the first terminal event until the exact player is
/// installed; cancellation always discards buffered and future events.
nonisolated final class BundledAudioNativeRelay: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var accepted = false
    private var cancelled = false
    private var terminal: BundledAudioTerminalEvent?
    private let report: @Sendable (BundledAudioTerminalEvent) -> Void

    init(report: @escaping @Sendable (BundledAudioTerminalEvent) -> Void) { self.report = report }

    func emit(_ event: BundledAudioTerminalEvent) {
        lock.withLock {
            guard !cancelled, terminal == nil else { return }
            terminal = event
            if accepted { report(event) }
        }
    }

    func accept() {
        lock.withLock {
            guard !cancelled, !accepted else { return }
            accepted = true
            if let terminal { report(terminal) }
        }
    }

    func cancel() { lock.withLock { cancelled = true; terminal = nil } }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        emit(.finished(flag))
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        emit(.decodeFailed(error?.localizedDescription ?? "Audio could not be decoded."))
    }
}

@MainActor
@Observable
final class BundledSentenceAudioPlayer: NSObject, AVAudioPlayerDelegate {
    typealias ResolveAsset = @MainActor (String) -> URL?
    typealias ActivateSession = @MainActor (@escaping @MainActor (Error?) -> Void) -> Void
    typealias MakePlayer = @MainActor (URL, AVAudioPlayerDelegate) throws -> any BundledSentencePlayback

    private let resolveAsset: ResolveAsset
    private let activateSession: ActivateSession
    private let makePlayer: MakePlayer
    private let useBackgroundPreparation: Bool
    private var audioPlayer: (any BundledSentencePlayback)?
    private var playToken = UUID()
    private var activeOnFailure: (@MainActor () -> Void)?
    private var startPermit: BundledAudioStartPermit?
    private var productionRelay: BundledAudioNativeRelay?
    private(set) var isPlaying: Bool = false
    private(set) var isPreparing: Bool = false
    var playbackRate: Float = 1.0
    private(set) var replayCount: Int = 0
    private(set) var loadError: String? = nil
    private(set) var loadedFilename: String? = nil
    private(set) var didFinishSuccessfully = false

    /// Native observation, distinct from the accepted-start UI latch.
    var nativeIsPlaying: Bool { audioPlayer?.isPlaying == true }

    private func validMilliseconds(_ seconds: TimeInterval?) -> Int? {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        let milliseconds = seconds * 1000.0
        guard milliseconds.isFinite, milliseconds < Double(Int.max) else { return nil }
        return Int(milliseconds)
    }

    var nativePositionMs: Int? { validMilliseconds(audioPlayer?.currentTime) }
    var nativeDurationMs: Int? { validMilliseconds(audioPlayer?.duration) }

    var currentTimeMs: Int {
        guard let position = audioPlayer?.currentTime, position.isFinite, position >= 0 else { return 0 }
        let milliseconds = position * 1000.0
        guard milliseconds < Double(Int.max) else { return Int.max }
        return Int(milliseconds)
    }

    override init() {
        resolveAsset = { BundledSentenceAudioPlayer.bundledAssetURL(filename: $0) }
        activateSession = { ready in
            AudioSessionCoordinator.shared.activate(
                category: .playback, mode: .default, options: [], onMainReady: ready
            )
        }
        makePlayer = { url, delegate in
            let player = try AVAudioPlayer(contentsOf: url)
            player.delegate = delegate
            return player
        }
        useBackgroundPreparation = true
        super.init()
    }

    init(resolveAsset: @escaping ResolveAsset, activateSession: @escaping ActivateSession,
         makePlayer: @escaping MakePlayer) {
        self.resolveAsset = resolveAsset
        self.activateSession = activateSession
        self.makePlayer = makePlayer
        useBackgroundPreparation = false
        super.init()
    }

    // Every explicit seek is a new generation and player. A queued completion
    // from the old AVAudioPlayer must not end the newly requested playback.
    // Admission is a synchronous, read-only check of the caller's captured owner
    // and visit, repeated at the actual deferred audio start boundary.
    func seekAndPlay(filename: String, startMs: Int, rate: Float? = nil,
                     admit: @escaping @MainActor () -> Bool = { true }) {
        guard admit() else { return }
        if let rate { playbackRate = Self.clampedRate(rate) }
        play(filename: filename, startMs: startMs, admit: admit)
    }

    func play(filename: String, startMs: Int = 0,
              admit: @escaping @MainActor () -> Bool = { true },
              onFailure: (@MainActor () -> Void)? = nil) {
        guard admit() else { return }
        // Invalidate before resolving the asset: even a missing second request
        // stops the previous player and denies its pending activation callback.
        invalidatePlayback()
        loadError = nil
        let token = playToken
        activeOnFailure = onFailure
        guard !filename.isEmpty, let url = resolveAsset(filename) else {
            fail(token, message: "Audio asset not found: \(filename)")
            return
        }
        guard startMs >= 0 else {
            fail(token, message: "Audio start position is outside the asset.")
            return
        }
        let targetStart = Double(startMs) / 1000.0
        guard admitsPlayback(token, using: admit) else { return }
        isPreparing = true
        activateSession { [weak self] error in
            guard let self, self.isPreparing, self.admitsPlayback(token, using: admit) else { return }
            if let error {
                self.isPreparing = false
                self.fail(token, message: error.localizedDescription)
                return
            }
            if self.useBackgroundPreparation {
                self.prepareNative(url: url, filename: filename, targetStart: targetStart, token: token, admit: admit)
                return
            }
            self.isPreparing = false
            do {
                guard self.admitsPlayback(token, using: admit) else { return }
                let player = try self.makePlayer(url, self)
                guard self.admitsPlayback(token, using: admit) else { player.stop(); return }
                let duration = player.duration
                guard duration.isFinite, duration > 0, targetStart < duration else {
                    player.stop()
                    self.fail(token, message: "Audio start position is outside the asset.")
                    return
                }
                player.enableRate = true
                player.rate = Self.clampedRate(self.playbackRate)
                guard self.admitsPlayback(token, using: admit) else { player.stop(); return }
                guard player.prepareToPlay() else {
                    player.stop()
                    self.fail(token, message: "Audio playback could not be prepared.")
                    return
                }
                player.currentTime = targetStart
                guard self.admitsPlayback(token, using: admit) else { player.stop(); return }
                guard player.play() else {
                    player.stop()
                    self.fail(token, message: "Audio playback did not start.")
                    return
                }
                guard self.admitsPlayback(token, using: admit) else { player.stop(); return }
                self.audioPlayer = player
                self.loadedFilename = filename
                self.isPlaying = true
                self.replayCount += 1
                self.activeOnFailure = nil
            } catch {
                self.fail(token, message: error.localizedDescription)
            }
        }
    }

    private func prepareNative(url: URL, filename: String, targetStart: Double, token: UUID,
                               admit: @escaping @MainActor () -> Bool) {
        let permit = BundledAudioStartPermit()
        startPermit = permit
        let relay = BundledAudioNativeRelay { [weak self] event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.playToken == token, let player = self.audioPlayer else { return }
                    switch event {
                    case .finished(let flag): self.finishPlayback(player, successfully: flag)
                    case .decodeFailed(let message):
                        self.invalidatePlayback()
                        self.loadError = message
                    }
                }
            }
        }
        productionRelay = relay
        let requestedRate = Self.clampedRate(playbackRate)
        AudioSessionCoordinator.shared.performPlaybackWork { [weak self] in
            guard permit.isCurrent() else { return }
            let result: Result<BundledAudioUncheckedBox<AVAudioPlayer>, NSError>
            do {
                let native = try AVAudioPlayer(contentsOf: url)
                let duration = native.duration
                guard duration.isFinite, duration > 0, targetStart < duration else {
                    native.stop()
                    throw NSError(domain: "BundledSentenceAudioPlayer", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Audio start position is outside the asset."])
                }
                native.enableRate = true
                native.rate = requestedRate
                guard permit.isCurrent() else { native.stop(); return }
                guard native.prepareToPlay() else {
                    native.stop()
                    throw NSError(domain: "BundledSentenceAudioPlayer", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "Audio playback could not be prepared."])
                }
                guard permit.isCurrent() else { native.stop(); return }
                native.currentTime = targetStart
                result = .success(BundledAudioUncheckedBox(value: native))
            } catch {
                result = .failure(error as NSError)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, permit.isCurrent(), self.isPreparing,
                          self.admitsPlayback(token, using: admit) else {
                        relay.cancel()
                        if case .success(let box) = result { Self.stopNative(box) }
                        return
                    }
                    switch result {
                    case .failure(let error): self.fail(token, message: error.localizedDescription)
                    case .success(let box):
                        // After native preparation, the exact current owner
                        // must approve the start, not merely its eventual UI callback.
                        self.startPreparedNative(box, filename: filename, token: token,
                                                  permit: permit, relay: relay, admit: admit)
                    }
                }
            }
        }
    }

    private func startPreparedNative(_ box: BundledAudioUncheckedBox<AVAudioPlayer>, filename: String,
                                     token: UUID, permit: BundledAudioStartPermit,
                                     relay: BundledAudioNativeRelay,
                                     admit: @escaping @MainActor () -> Bool) {
        guard permit.isCurrent(), admitsPlayback(token, using: admit) else {
            relay.cancel(); Self.stopNative(box); return
        }
        let rate = Self.clampedRate(playbackRate)
        AudioSessionCoordinator.shared.performPlaybackWork { [weak self] in
            guard permit.isCurrent() else {
                relay.cancel(); box.value.stop(); return
            }
            let native = box.value
            native.delegate = relay
            native.rate = rate
            guard let started = permit.startOnce({ native.play() }) else {
                relay.cancel(); native.delegate = nil; native.stop(); return
            }
            guard permit.isCurrent() else {
                relay.cancel(); native.delegate = nil; native.stop(); return
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, permit.isCurrent(), self.isPreparing,
                          self.admitsPlayback(token, using: admit) else {
                        relay.cancel(); Self.stopNative(box); return
                    }
                    self.isPreparing = false
                    guard started else {
                        relay.cancel(); Self.stopNative(box)
                        self.fail(token, message: "Audio playback did not start.")
                        return
                    }
                    // Transfer ownership from the queue only once it has
                    // finished touching the native player. Current playback
                    // observations/settings retain their existing main path.
                    let latestRate = Self.clampedRate(self.playbackRate)
                    if box.value.rate != latestRate { box.value.rate = latestRate }
                    self.audioPlayer = box.value
                    self.loadedFilename = filename
                    self.isPlaying = true
                    self.replayCount += 1
                    self.activeOnFailure = nil
                    relay.accept()
                }
            }
        }
    }

    private static func stopNative(_ box: BundledAudioUncheckedBox<AVAudioPlayer>) {
        AudioSessionCoordinator.shared.performPlaybackWork {
            box.value.delegate = nil
            box.value.stop()
        }
    }

    private static func bundledAssetURL(filename: String) -> URL? {
        let cleanPath = filename.hasPrefix("audio/") ? String(filename.dropFirst(6)) : filename
        let nsClean = cleanPath as NSString
        let relDir = nsClean.deletingLastPathComponent
        let baseName = (nsClean.lastPathComponent as NSString).deletingPathExtension
        let ext = nsClean.pathExtension.isEmpty ? "mp3" : nsClean.pathExtension
        let subdir = relDir.isEmpty ? "audio" : "audio/\(relDir)"

        return Bundle.main.url(forResource: baseName, withExtension: ext, subdirectory: subdir)
            ?? Bundle.main.url(forResource: baseName, withExtension: ext, subdirectory: "audio")
            ?? Bundle.main.url(forResource: baseName, withExtension: ext)
            ?? Bundle.main.url(forResource: filename, withExtension: nil, subdirectory: "audio")
            ?? Bundle.main.url(forResource: filename, withExtension: nil)
    }

    private static func clampedRate(_ rate: Float) -> Float {
        rate.isFinite ? max(0.5, min(2.0, rate)) : 1.0
    }

    func setRate(_ rate: Float) {
        let clamped = Self.clampedRate(rate)
        playbackRate = clamped
        audioPlayer?.enableRate = true
        audioPlayer?.rate = clamped
    }

    private func admitsPlayback(_ token: UUID, using admit: @MainActor () -> Bool) -> Bool {
        guard playToken == token else { return false }
        let allowed = admit()
        guard playToken == token else { return false }
        guard allowed else {
            invalidatePlayback()
            return false
        }
        return true
    }

    private func invalidatePlayback() {
        playToken = UUID()
        activeOnFailure = nil
        startPermit?.revoke()
        startPermit = nil
        productionRelay?.cancel()
        productionRelay = nil
        let old = audioPlayer
        audioPlayer = nil
        loadedFilename = nil
        isPlaying = false
        isPreparing = false
        didFinishSuccessfully = false
        if let native = old as? AVAudioPlayer {
            Self.stopNative(BundledAudioUncheckedBox(value: native))
        } else {
            old?.stop()
        }
    }

    private func fail(_ token: UUID, message: String) {
        guard playToken == token else { return }
        let failureCallback = activeOnFailure
        invalidatePlayback()
        loadError = message
        failureCallback?()
    }

    func stop() {
        invalidatePlayback()
    }

    // Exact matching native-player completion, shared with injected tests.
    func finishPlayback(_ player: any BundledSentencePlayback, successfully flag: Bool) {
        guard let current = audioPlayer, current === player else { return }
        invalidatePlayback()
        if flag {
            didFinishSuccessfully = true
        } else {
            loadError = "Audio playback did not finish successfully."
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.finishPlayback(player, successfully: flag)
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, let current = self.audioPlayer, current === player else { return }
            self.invalidatePlayback()
            self.loadError = error?.localizedDescription ?? "Audio could not be decoded."
        }
    }
}
