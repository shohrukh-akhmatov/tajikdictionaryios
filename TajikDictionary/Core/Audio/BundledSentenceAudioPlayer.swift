import Foundation
import AVFoundation
import SwiftUI

@MainActor
@Observable
final class BundledSentenceAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private var audioPlayer: AVAudioPlayer?
    private var playToken = 0
    var isPlaying: Bool = false
    var playbackRate: Float = 1.0
    var replayCount: Int = 0
    var loadError: String? = nil
    private var loadedFilename: String? = nil

    var currentTimeMs: Int {
        Int((audioPlayer?.currentTime ?? 0) * 1000.0)
    }

    override init() {
        super.init()
    }

    func seekAndPlay(filename: String, startMs: Int, rate: Float? = nil) {
        if let rate { playbackRate = max(0.5, min(2.0, rate)) }
        if loadedFilename == filename, let player = audioPlayer {
            loadError = nil
            player.currentTime = max(0, Double(startMs) / 1000.0)
            player.enableRate = true
            player.rate = playbackRate
            player.play()
            isPlaying = true
            return
        }
        play(filename: filename, startMs: startMs)
    }

    func play(filename: String, startMs: Int = 0) {
        loadError = nil
        loadedFilename = filename
        let cleanPath = filename.hasPrefix("audio/") ? String(filename.dropFirst(6)) : filename
        let nsClean = cleanPath as NSString
        let relDir = nsClean.deletingLastPathComponent
        let baseName = (nsClean.lastPathComponent as NSString).deletingPathExtension
        let ext = nsClean.pathExtension.isEmpty ? "mp3" : nsClean.pathExtension
        let subdir = relDir.isEmpty ? "audio" : "audio/\(relDir)"

        let url = Bundle.main.url(forResource: baseName, withExtension: ext, subdirectory: subdir)
            ?? Bundle.main.url(forResource: baseName, withExtension: ext, subdirectory: "audio")
            ?? Bundle.main.url(forResource: baseName, withExtension: ext)
            ?? Bundle.main.url(forResource: filename, withExtension: nil, subdirectory: "audio")
            ?? Bundle.main.url(forResource: filename, withExtension: nil)

        guard let url else {
            loadError = "Audio asset not found: \(filename)"
            isPlaying = false
            return
        }
        play(url: url, startMs: startMs)
    }

    private func play(url: URL, startMs: Int = 0) {
        playToken += 1
        let token = playToken
        audioPlayer?.stop()
        audioPlayer = nil
        isPlaying = false
        let targetRate = max(0.5, min(2.0, playbackRate))
        let targetStart = max(0, Double(startMs) / 1000.0)

        AudioSessionCoordinator.shared.activate(
            category: .playback,
            mode: .default,
            options: []
        ) { [weak self] error in
            guard let self, self.playToken == token else { return }
            if let error {
                self.loadError = error.localizedDescription
                self.isPlaying = false
                return
            }
            do {
                let player = try AVAudioPlayer(contentsOf: url)
                player.delegate = self
                player.enableRate = true
                player.rate = targetRate
                player.prepareToPlay()
                if targetStart > 0 {
                    player.currentTime = targetStart
                }
                player.play()
                self.audioPlayer = player
                self.isPlaying = true
                self.replayCount += 1
            } catch {
                self.loadError = error.localizedDescription
                self.isPlaying = false
            }
        }
    }

    func setRate(_ rate: Float) {
        let clamped = max(0.5, min(2.0, rate))
        playbackRate = clamped
        audioPlayer?.enableRate = true
        audioPlayer?.rate = clamped
    }

    func stop() {
        playToken += 1
        audioPlayer?.stop()
        audioPlayer = nil
        isPlaying = false
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.audioPlayer === player else { return }
            self.isPlaying = false
        }
    }
}
