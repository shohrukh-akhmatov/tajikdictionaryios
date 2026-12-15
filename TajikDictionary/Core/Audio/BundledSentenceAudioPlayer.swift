import Foundation
import AVFoundation
import SwiftUI

@Observable
class BundledSentenceAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private var audioPlayer: AVAudioPlayer?
    var isPlaying: Bool = false
    var playbackRate: Float = 1.0
    var replayCount: Int = 0

    override init() {
        super.init()
    }

    func play(filename: String) {
        guard let url = Bundle.main.url(forResource: filename, withExtension: nil, subdirectory: "audio") else {
            // Also try without subdirectory in case it's flat
            guard let fallbackUrl = Bundle.main.url(forResource: filename, withExtension: nil) else {
                print("Audio file not found: \(filename)")
                return
            }
            play(url: fallbackUrl)
            return
        }
        play(url: url)
    }

    private func play(url: URL) {
        do {
            audioPlayer?.stop()
            audioPlayer = try AVAudioPlayer(contentsOf: url)
            audioPlayer?.delegate = self
            audioPlayer?.enableRate = true
            audioPlayer?.rate = playbackRate
            audioPlayer?.play()
            isPlaying = true
            replayCount += 1
        } catch {
            print("Failed to play audio: \(error)")
        }
    }

    func setRate(_ rate: Float) {
        playbackRate = rate
        if isPlaying {
            audioPlayer?.rate = rate
        }
    }

    func stop() {
        audioPlayer?.stop()
        isPlaying = false
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        isPlaying = false
    }
}
