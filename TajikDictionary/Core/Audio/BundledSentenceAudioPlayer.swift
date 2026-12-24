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

@MainActor
@Observable
final class BundledSentenceAudioPlayer: NSObject, AVAudioPlayerDelegate {
    typealias ResolveAsset = @MainActor (String) -> URL?
    typealias ActivateSession = @MainActor (@escaping @MainActor (Error?) -> Void) -> Void
    typealias MakePlayer = @MainActor (URL, AVAudioPlayerDelegate) throws -> any BundledSentencePlayback

    private let resolveAsset: ResolveAsset
    private let activateSession: ActivateSession
    private let makePlayer: MakePlayer
    private var audioPlayer: (any BundledSentencePlayback)?
    private var playToken = UUID()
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
        super.init()
    }

    init(resolveAsset: @escaping ResolveAsset, activateSession: @escaping ActivateSession,
         makePlayer: @escaping MakePlayer) {
        self.resolveAsset = resolveAsset
        self.activateSession = activateSession
        self.makePlayer = makePlayer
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
              admit: @escaping @MainActor () -> Bool = { true }) {
        guard admit() else { return }
        // Invalidate before resolving the asset: even a missing second request
        // stops the previous player and denies its pending activation callback.
        invalidatePlayback()
        loadError = nil
        let token = playToken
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
            self.isPreparing = false
            if let error {
                self.fail(token, message: error.localizedDescription)
                return
            }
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
            } catch {
                self.fail(token, message: error.localizedDescription)
            }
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
        let old = audioPlayer
        audioPlayer = nil
        loadedFilename = nil
        isPlaying = false
        isPreparing = false
        didFinishSuccessfully = false
        old?.stop()
    }

    private func fail(_ token: UUID, message: String) {
        guard playToken == token else { return }
        invalidatePlayback()
        loadError = message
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
