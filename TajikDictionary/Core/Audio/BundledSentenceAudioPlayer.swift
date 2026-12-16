import Foundation
import AVFoundation
import SwiftUI

@MainActor
@Observable
final class BundledSentenceAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private var audioPlayer: AVAudioPlayer?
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
        play(filename: filename)
        if loadError == nil, let player = audioPlayer, startMs > 0 {
            player.currentTime = Double(startMs) / 1000.0
        }
    }

    func play(filename: String) {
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
        play(url: url)
    }

    private func play(url: URL) {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)

            audioPlayer?.stop()
            let player = try AVAudioPlayer(contentsOf: url)
            player.delegate = self
            player.enableRate = true
            player.rate = max(0.5, min(2.0, playbackRate))
            player.play()
            audioPlayer = player
            isPlaying = true
            replayCount += 1
        } catch {
            loadError = error.localizedDescription
            isPlaying = false
        }
    }

    func setRate(_ rate: Float) {
        let clamped = max(0.5, min(2.0, rate))
        playbackRate = clamped
        audioPlayer?.enableRate = true
        audioPlayer?.rate = clamped
    }

    func stop() {
        audioPlayer?.stop()
        audioPlayer = nil
        isPlaying = false
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.isPlaying = false
        }
    }
}
