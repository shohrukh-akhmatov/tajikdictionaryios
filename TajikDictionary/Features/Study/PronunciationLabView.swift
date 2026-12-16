import AVFoundation
import SwiftUI

struct MinimalPairItem: Identifiable {
    let id: String
    let wordA: String
    let ipaA: String
    let wordB: String
    let ipaB: String
    let contrastNote: String
}

struct PronunciationLabView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @State private var selectedTab = 0 // 0 = Minimal Pairs, 1 = Ear Trainer, 2 = 4s Shadowing
    @State private var slowSpeed = false
    @State private var audioPlayer = BundledSentenceAudioPlayer()

    // Ear trainer state
    @State private var earIndex = 0
    @State private var earTargetIsA = true
    @State private var earFeedback: (isCorrect: Bool, message: String)?
    @State private var earScore = 0
    @State private var earAttempts = 0

    // Shadowing state
    @State private var clipIndex = 0
    @State private var isRecording = false
    @State private var recorder: AVAudioRecorder?
    @State private var playbackPlayer: AVAudioPlayer?
    @State private var hasRecordedClip = false
    @State private var micStatusMessage: String?

    private let minimalPairs: [MinimalPairItem] = [
        MinimalPairItem(id: "mp_short_long_i", wordA: "ship", ipaA: "/ʃɪp/", wordB: "sheep", ipaB: "/ʃiːp/", contrastNote: "Short relaxed /ɪ/ vs tense long /iː/. Keep 'ship' brief and open."),
        MinimalPairItem(id: "mp_theta_s", wordA: "think", ipaA: "/θɪŋk/", wordB: "sink", ipaB: "/sɪŋk/", contrastNote: "Place tongue tip gently between teeth for /θ/; keep behind teeth for /s/."),
        MinimalPairItem(id: "mp_eth_z", wordA: "they", ipaA: "/ðeɪ/", wordB: "zoo", ipaB: "/zuː/", contrastNote: "Voiced dental /ð/ touches upper teeth; /z/ hisses behind the ridge."),
        MinimalPairItem(id: "mp_ae_e", wordA: "pan", ipaA: "/pæn/", wordB: "pen", ipaB: "/pen/", contrastNote: "Drop jaw lower and wider for /æ/ in 'pan' than for mid /e/ in 'pen'."),
        MinimalPairItem(id: "mp_w_v", wordA: "wine", ipaA: "/waɪn/", wordB: "vine", ipaB: "/vaɪn/", contrastNote: "Round lips for /w/ without touching teeth; touch upper teeth to lower lip for /v/."),
        MinimalPairItem(id: "mp_ng_nk", wordA: "sing", ipaA: "/sɪŋ/", wordB: "sink", ipaB: "/sɪŋk/", contrastNote: "Release a pure nasal /ŋ/ in 'sing' without adding a final /k/ or /g/ burst."),
        MinimalPairItem(id: "mp_p_b", wordA: "pat", ipaA: "/pæt/", wordB: "bat", ipaB: "/bæt/", contrastNote: "Release a strong puff of air for initial /p/ vs voiced /b/."),
        MinimalPairItem(id: "mp_r_l", wordA: "right", ipaA: "/raɪt/", wordB: "light", ipaB: "/laɪt/", contrastNote: "Curl tongue slightly back without touching roof for /r/; press tip to ridge for /l/."),
    ]

    private var shadowingClips: [(text: String, asset: String)] {
        let entries = PrebundledAudioCatalog.shared.sentenceEntries(for: .english, naturalOnly: true)
        if !entries.isEmpty { return entries }
        return [(text: "practice makes perfect when learning a new language.", asset: "en_sentence_2.mp3")]
    }

    private var recordingURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("zabonomuz_shadow_clip.m4a")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Mode", selection: $selectedTab) {
                    Text("Minimal Pairs").tag(0)
                    Text("Ear Trainer").tag(1)
                    Text("4s Shadowing").tag(2)
                }
                .pickerStyle(.segmented)
                .padding()

                Toggle("Slow Playback (0.75×)", isOn: $slowSpeed)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                    .onChange(of: slowSpeed) { _, isSlow in
                        audioPlayer.setRate(isSlow ? 0.75 : 1.0)
                    }

                ScrollView {
                    VStack(spacing: 16) {
                        if selectedTab == 0 {
                            minimalPairsView
                        } else if selectedTab == 1 {
                            earTrainerView
                        } else {
                            shadowingView
                        }
                    }
                    .padding()
                }
            }
            .background(AppTheme.background)
            .navigationTitle("Pronunciation Lab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        stopAllAudio()
                        dismiss()
                    }
                }
            }
            .onDisappear {
                stopAllAudio()
            }
        }
    }

    private var minimalPairsView: some View {
        VStack(spacing: 14) {
            ForEach(minimalPairs) { item in
                AppCard(cornerRadius: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(item.contrastNote)
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)

                        HStack(spacing: 12) {
                            Button {
                                speakWord(item.wordA)
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .foregroundStyle(AppTheme.accent)
                                    Text(item.wordA).font(.headline)
                                    Text(item.ipaA).font(.caption.monospaced()).foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding()
                                .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.adaptivePlain)

                            Button {
                                speakWord(item.wordB)
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .foregroundStyle(.blue)
                                    Text(item.wordB).font(.headline)
                                    Text(item.ipaB).font(.caption.monospaced()).foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding()
                                .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                    }
                    .padding(14)
                }
            }
        }
    }

    private var earTrainerView: some View {
        let pair = minimalPairs[earIndex % minimalPairs.count]
        return VStack(spacing: 18) {
            AppCard(cornerRadius: 20) {
                VStack(spacing: 14) {
                    Text("Score: \(earScore) / \(earAttempts)")
                        .font(.caption.bold())
                        .foregroundStyle(AppTheme.textSecondary)

                    Text("Which word did you hear?")
                        .font(.title3.bold())

                    Text(pair.contrastNote)
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                        .multilineTextAlignment(.center)

                    Button {
                        playCurrentEarTarget(pair: pair)
                    } label: {
                        Label("Play Sound", systemImage: "play.circle.fill")
                            .font(.headline)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)

                    HStack(spacing: 12) {
                        Button {
                            submitEarChoice(choseA: true, pair: pair)
                        } label: {
                            VStack {
                                Text(pair.wordA).font(.headline)
                                Text(pair.ipaA).font(.caption.monospaced())
                            }
                            .frame(maxWidth: .infinity)
                            .padding()
                        }
                        .buttonStyle(.adaptiveBordered)
                        .disabled(earFeedback != nil)

                        Button {
                            submitEarChoice(choseA: false, pair: pair)
                        } label: {
                            VStack {
                                Text(pair.wordB).font(.headline)
                                Text(pair.ipaB).font(.caption.monospaced())
                            }
                            .frame(maxWidth: .infinity)
                            .padding()
                        }
                        .buttonStyle(.adaptiveBordered)
                        .disabled(earFeedback != nil)
                    }

                    if let earFeedback {
                        Text(earFeedback.message)
                            .font(.subheadline.bold())
                            .foregroundStyle(earFeedback.isCorrect ? .green : .orange)
                        Button("Next Pair") {
                            earIndex = (earIndex + 1) % minimalPairs.count
                            earTargetIsA = Bool.random()
                            self.earFeedback = nil
                            let nextPair = minimalPairs[earIndex]
                            playCurrentEarTarget(pair: nextPair)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                    }
                }
                .padding(18)
            }
        }
    }

    private var shadowingView: some View {
        let clip = shadowingClips[clipIndex % shadowingClips.count]
        return VStack(spacing: 18) {
            AppCard(cornerRadius: 20) {
                VStack(spacing: 14) {
                    Text("Clip \(clipIndex + 1) / \(shadowingClips.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.textSecondary)

                    Text("\"\(clip.text)\"")
                        .font(.title3.bold())
                        .multilineTextAlignment(.center)

                    HStack(spacing: 12) {
                        Button {
                            clipIndex = (clipIndex - 1 + shadowingClips.count) % shadowingClips.count
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .buttonStyle(.adaptiveBordered)

                        Button {
                            audioPlayer.setRate(slowSpeed ? 0.75 : 1.0)
                            audioPlayer.play(filename: clip.asset)
                        } label: {
                            Label("Listen Native", systemImage: "play.circle.fill")
                                .font(.headline)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)

                        Button {
                            clipIndex = (clipIndex + 1) % shadowingClips.count
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .buttonStyle(.adaptiveBordered)
                    }

                    if let err = audioPlayer.loadError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(20)
            }

            VStack(spacing: 12) {
                Text(isRecording ? "Recording 4s shadow clip…" : "Tap to record your voice & compare")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)

                Button {
                    if isRecording {
                        stopRecording()
                    } else {
                        startRecording()
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(isRecording ? Color.red : AppTheme.accent)
                            .frame(width: 76, height: 76)
                        Image(systemName: isRecording ? "square.fill" : "mic.fill")
                            .font(.title)
                            .foregroundStyle(.white)
                    }
                }

                if hasRecordedClip && !isRecording {
                    Button {
                        playRecordedShadow()
                    } label: {
                        Label("Play Back Your Voice", systemImage: "waveform")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.adaptiveBordered)
                }

                if let micStatusMessage {
                    Text(micStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }

    private func speakWord(_ word: String) {
        let rate: Float = slowSpeed ? 0.75 : 1.0
        audioPlayer.setRate(rate)
        audioPlayer.play(filename: "audio/pron_lab/\(word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).mp3")
        if audioPlayer.loadError != nil {
            let ttsRate: Float = slowSpeed ? 0.35 : settings.avSpeechRate
            SpeechSpeaker.shared.speak(word, language: .english, rate: ttsRate)
        }
    }

    private func playCurrentEarTarget(pair: MinimalPairItem) {
        let word = earTargetIsA ? pair.wordA : pair.wordB
        speakWord(word)
    }

    private func submitEarChoice(choseA: Bool, pair: MinimalPairItem) {
        earAttempts += 1
        let expected = earTargetIsA ? pair.wordA : pair.wordB
        let actual = choseA ? pair.wordA : pair.wordB
        let ok = choseA == earTargetIsA
        if ok {
            earScore += 1
            earFeedback = (true, "Correct! That was '\(expected)'.")
        } else {
            earFeedback = (false, "That was '\(expected)' (\(earTargetIsA ? pair.ipaA : pair.ipaB)).")
            settings.recordErrorEvent(
                context: modelContext,
                category: "pronunciation:\(pair.id)",
                source: "pronunciation_lab",
                itemId: pair.id,
                sessionId: "ear_trainer",
                expectedText: expected,
                actualText: actual
            )
        }
    }

    private func startRecording() {
        micStatusMessage = nil
        AVAudioApplication.requestRecordPermission { granted in
            Task { @MainActor in
                guard granted else {
                    micStatusMessage = "Microphone permission is required to record your pronunciation."
                    return
                }
                do {
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
                    try session.setActive(true)
                    let settings: [String: Any] = [
                        AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                        AVSampleRateKey: 16000,
                        AVNumberOfChannelsKey: 1,
                        AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
                    ]
                    let rec = try AVAudioRecorder(url: recordingURL, settings: settings)
                    rec.record(forDuration: 4.0)
                    recorder = rec
                    isRecording = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(4.1))
                        if isRecording {
                            stopRecording()
                        }
                    }
                } catch {
                    micStatusMessage = "Could not start recording: \(error.localizedDescription)"
                    isRecording = false
                }
            }
        }
    }

    private func stopRecording() {
        recorder?.stop()
        recorder = nil
        isRecording = false
        hasRecordedClip = FileManager.default.fileExists(atPath: recordingURL.path)
    }

    private func playRecordedShadow() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(contentsOf: recordingURL)
            p.play()
            playbackPlayer = p
        } catch {
            micStatusMessage = "Playback failed: \(error.localizedDescription)"
        }
    }

    private func stopAllAudio() {
        audioPlayer.stop()
        recorder?.stop()
        playbackPlayer?.stop()
        SpeechSpeaker.shared.stop()
        try? FileManager.default.removeItem(at: recordingURL)
        hasRecordedClip = false
    }
}
