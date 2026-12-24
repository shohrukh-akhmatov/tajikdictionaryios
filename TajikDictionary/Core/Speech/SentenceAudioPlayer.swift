import AVFoundation
import Foundation
import Combine

/// Manages audio playback for pre-bundled practice sentence assets using `AVAudioPlayer`.
@MainActor
final class SentenceAudioPlayer: NSObject, ObservableObject {
    static let shared = SentenceAudioPlayer()

    @Published private(set) var isPlaying = false
    @Published private(set) var currentAsset: String?

    private let playback = SentencePlaybackWorker()
    private var playToken = UUID()
    private let catalog = PrebundledAudioCatalog.shared

    private override init() {
        super.init()
    }

    func hasAudio(for language: Language, text: String) -> Bool {
        catalog.hasAudio(for: language, text: text)
    }

    @discardableResult
    func playSentence(language: Language, text: String, rate: Float = 1.0) -> Bool {
        guard let assetPath = catalog.audioAsset(for: language, text: text) else { return false }
        return playAsset(assetPath: assetPath, rate: rate)
    }

    @discardableResult
    func playAsset(assetPath: String, rate: Float = 1.0) -> Bool {
        stop()

        let cleanPath = assetPath.hasPrefix("audio/") ? String(assetPath.dropFirst(6)) : assetPath
        let nsClean = cleanPath as NSString
        let relDir = nsClean.deletingLastPathComponent
        let filename = (nsClean.lastPathComponent as NSString).deletingPathExtension
        let ext = nsClean.pathExtension.isEmpty ? "mp3" : nsClean.pathExtension
        let subdir = relDir.isEmpty ? "audio" : "audio/\(relDir)"

        let url = Bundle.main.url(forResource: filename, withExtension: ext, subdirectory: subdir)
            ?? Bundle.main.url(forResource: filename, withExtension: ext, subdirectory: "audio")
            ?? Bundle.main.url(forResource: filename, withExtension: ext)

        guard let url else {
            return false
        }

        playToken = UUID()
        let token = playToken
        playback.authorize(token)
        let clampedRate = max(0.5, min(2.0, rate))
        self.currentAsset = assetPath
        self.isPlaying = true

        AudioSessionCoordinator.shared.activate(
            category: .playback,
            mode: .default,
            options: []
        ) { [weak self] error in
            guard let self, self.playToken == token else { return }
            guard error == nil else {
                self.isPlaying = false
                self.currentAsset = nil
                return
            }
            self.playback.start(url: url, rate: clampedRate, token: token) { [weak self] playing in
                guard let self, self.playToken == token else { return }
                self.isPlaying = playing
                self.currentAsset = playing ? assetPath : nil
            }
        }
        return true
    }

    func stop() {
        playToken = UUID()
        playback.cancel()
        isPlaying = false
        currentAsset = nil
    }
}

/// AVAudioPlayer preparation, start and stop synchronously acquire/release
/// audio hardware. Keep every native operation on the session coordinator's
/// serial background queue; only the published UI state is main-actor bound.
private final class SentencePlaybackWorker: @unchecked Sendable {
    private typealias Update = @MainActor @Sendable (Bool) -> Void
    private let authorization = NSLock()
    private var authorizedToken: UUID? // protected by authorization
    private var player: AVAudioPlayer? // session queue only
    private var delegate: CompletionDelegate? // session queue only
    private var activeToken: UUID? // session queue only

    func authorize(_ token: UUID) {
        authorization.withLock { authorizedToken = token }
    }

    private func isAuthorized(_ token: UUID) -> Bool {
        authorization.withLock { authorizedToken == token }
    }

    func cancel() {
        authorization.withLock { authorizedToken = nil }
        AudioSessionCoordinator.shared.performPlaybackWork { [self] in
            stopCurrent()
        }
    }

    private func stopCurrent() {
        player?.delegate = nil
        player?.stop()
        player = nil
        delegate = nil
        activeToken = nil
    }

    fileprivate func start(url: URL, rate: Float, token: UUID,
                           update: @escaping @MainActor @Sendable (Bool) -> Void) {
        AudioSessionCoordinator.shared.performPlaybackWork { [self] in
            guard isAuthorized(token) else { return }
            stopCurrent()
            do {
                let native = try AVAudioPlayer(contentsOf: url)
                native.enableRate = true
                native.rate = rate
                let callback = CompletionDelegate { [weak self] in
                    self?.finished(token: token, update: update)
                }
                native.delegate = callback
                guard isAuthorized(token) else { return }
                guard native.prepareToPlay(), isAuthorized(token), native.play(),
                      isAuthorized(token) else {
                    native.delegate = nil
                    native.stop()
                    publish(false, token: token, update: update)
                    return
                }
                player = native
                delegate = callback
                activeToken = token
                publish(true, token: token, update: update)
            } catch {
                publish(false, token: token, update: update)
            }
        }
    }

    private func finished(token: UUID, update: @escaping Update) {
        AudioSessionCoordinator.shared.performPlaybackWork { [self] in
            guard activeToken == token else { return }
            stopCurrent()
            publish(false, token: token, update: update)
        }
    }

    private func publish(_ playing: Bool, token: UUID, update: @escaping Update) {
        DispatchQueue.main.async { [self] in
            guard isAuthorized(token) else { return }
            update(playing)
        }
    }

    private final class CompletionDelegate: NSObject, AVAudioPlayerDelegate {
        nonisolated private let completion: @Sendable () -> Void
        nonisolated init(completion: @escaping @Sendable () -> Void) {
            self.completion = completion
        }

        nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
            completion()
        }

        nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
            completion()
        }
    }
}
