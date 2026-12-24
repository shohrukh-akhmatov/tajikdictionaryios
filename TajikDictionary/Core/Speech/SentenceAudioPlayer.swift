import AVFoundation
import Foundation
import Combine

/// Manages audio playback for pre-bundled practice sentence assets using `AVAudioPlayer`.
@MainActor
final class SentenceAudioPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = SentenceAudioPlayer()

    @Published private(set) var isPlaying = false
    @Published private(set) var currentAsset: String?

    private var audioPlayer: AVAudioPlayer?
    private var playToken = 0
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

        playToken += 1
        let token = playToken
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
            do {
                let player = try AVAudioPlayer(contentsOf: url)
                player.delegate = self
                player.enableRate = true
                player.rate = clampedRate
                player.prepareToPlay()
                player.play()
                self.audioPlayer = player
                self.currentAsset = assetPath
                self.isPlaying = true
            } catch {
                self.audioPlayer = nil
                self.isPlaying = false
                self.currentAsset = nil
            }
        }
        return true
    }

    func stop() {
        playToken += 1
        audioPlayer?.stop()
        audioPlayer = nil
        isPlaying = false
        currentAsset = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.audioPlayer === player else { return }
            self.audioPlayer = nil
            self.isPlaying = false
            self.currentAsset = nil
        }
    }
}
