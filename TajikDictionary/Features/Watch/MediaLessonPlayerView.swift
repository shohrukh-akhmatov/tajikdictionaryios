import SwiftUI
import AVKit

struct SubtitleCue: Identifiable {
    var id: String { "\(startTime)-\(text)" }
    let startTime: TimeInterval
    let endTime: TimeInterval
    let text: String
    let translationTg: String?
}

struct MediaLessonPlayerView: View {
    let lessonId: String
    var onClose: () -> Void = {}

    @Environment(SettingsStore.self) private var settings
    @State private var player: AVPlayer?
    @State private var isAudioOnly = false
    @State private var selectedWordForLookup: String?
    @State private var currentTime: TimeInterval = 0
    @State private var isPlaying = false

    // Sample subtitles
    private let cues: [SubtitleCue] = [
        SubtitleCue(startTime: 0.0, endTime: 3.5, text: "Good morning! Welcome to Dushanbe.", translationTg: "Subh ba khayr! Ba Dushanbe khush omoded."),
        SubtitleCue(startTime: 3.5, endTime: 7.0, text: "Which platform does the train leave from?", translationTg: "Poyezd az kador platforma harakat mekunsd?"),
        SubtitleCue(startTime: 7.0, endTime: 11.0, text: "The train leaves from platform number two in ten minutes.", translationTg: "Poyezd az platformai raqami du bad az dah daqiqa harakat mikunad.")
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isAudioOnly {
                    VStack(spacing: 16) {
                        Image(systemName: "headphones.circle.fill")
                            .font(.system(size: 72))
                            .foregroundStyle(AppTheme.accent)
                        Text("Data-Saver Audio Passage Mode")
                            .font(.headline)
                    }
                    .frame(height: 220)
                    .frame(maxWidth: .infinity)
                    .background(AppTheme.cardSubtle)
                } else if let player = player {
                    VideoPlayer(player: player)
                        .frame(height: 220)
                } else {
                    Rectangle()
                        .fill(Color.black)
                        .frame(height: 220)
                        .overlay {
                            ProgressView().tint(.white)
                        }
                }

                Toggle("Data-Saver (Audio Only)", isOn: $isAudioOnly)
                    .padding()

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Interactive Transcript")
                            .font(.headline)

                        ForEach(cues) { cue in
                            VStack(alignment: .leading, spacing: 6) {
                                FlowLayout(spacing: 4) {
                                    let words = cue.text.components(separatedBy: " ")
                                    ForEach(words.indices, id: \.self) { idx in
                                        let word = words[idx]
                                        Button {
                                            selectedWordForLookup = word.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
                                        } label: {
                                            Text(word)
                                                .font(.body.bold())
                                                .foregroundStyle(AppTheme.textPrimary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }

                                if let tg = cue.translationTg {
                                    Text(tg)
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.accent)
                                }
                            }
                            .padding()
                            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("Media Lesson")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        player?.pause()
                        onClose()
                    }
                }
            }
            .sheet(item: $selectedWordForLookup) { word in
                QuickLookupSheetView(query: word) { _ in }
            }
            .onAppear {
                setupPlayer()
            }
            .onDisappear {
                player?.pause()
            }
        }
    }

    private func setupPlayer() {
        // Fallback sample stream
        if let url = URL(string: "https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/ForBiggerBlazes.mp4") {
            player = AVPlayer(url: url)
            player?.play()
            isPlaying = true
        }
    }
}

extension String: Identifiable {
    public var id: String { self }
}
