import AVFoundation
import Foundation
import SwiftData
import SwiftUI

struct MinimalPairItem: Identifiable {
    let id: String
    let wordA: String
    let ipaA: String
    let wordB: String
    let ipaB: String
    let contrastNote: String
}

private struct EarQuestionScope: Equatable {
    let mountedVisit: UUID
    let question: UUID
    let pairID: String
    let profileActivation: UUID
    let practiceSession: UUID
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
    @State private var earMountedVisit: UUID?
    @State private var earQuestionReceipt = UUID()
    @State private var earFeedback: (isCorrect: Bool, message: String)?
    @State private var earScore = 0
    @State private var earAttempts = 0

    // Shadowing state
    @State private var clipIndex = 0
    @State private var labIsMounted = false
    @State private var shadowVisitID: UUID?
    @State private var shadowMic = ShadowMicOwnership()
    @State private var recorder: AVAudioRecorder?
    @State private var recorderTimeout: Task<Void, Never>?
    @State private var ownedClip: ShadowOwnedClip?
    @State private var playbackPlayer: AVAudioPlayer?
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

    private var currentShadowScope: ShadowMicScope? {
        guard labIsMounted, selectedTab == 2, let shadowVisitID else { return nil }
        return ShadowMicScope(
            visit: shadowVisitID,
            profileReceipt: settings.practiceSessionID,
            savedRoutesReceipt: settings.savedWordActivation,
            clip: clipIndex
        )
    }

    private var isRecording: Bool { recorder != nil && shadowMic.activeTake != nil }

    private var hasRecordedClip: Bool {
        guard let ownedClip, ownedClip.scope == currentShadowScope else { return false }
        return !isRecording && FileManager.default.fileExists(atPath: ownedClip.url.path)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Mode", selection: Binding(get: { selectedTab }, set: selectLabTab)) {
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
            .onAppear {
                guard !labIsMounted else { return }
                labIsMounted = true
                if selectedTab == 2 { shadowVisitID = UUID() }
            }
            .onChange(of: settings.practiceSessionID) { _, _ in
                reconcileShadowScope()
            }
            .onChange(of: settings.savedWordActivation) { _, _ in
                reconcileShadowScope()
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
        let renderedQuestion = currentEarQuestion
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
                            guard let renderedQuestion, renderedQuestion == currentEarQuestion,
                                  earFeedback == nil else { return }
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
                            guard let renderedQuestion, renderedQuestion == currentEarQuestion,
                                  earFeedback == nil else { return }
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
                            advanceEarPair(expected: renderedQuestion, afterFeedback: true)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                    } else {
                        Button(AppLanguage.localized("Skip")) {
                            advanceEarPair(expected: renderedQuestion, afterFeedback: false)
                        }
                        .buttonStyle(.adaptiveBordered)
                        .disabled(renderedQuestion == nil)
                    }
                }
                .padding(18)
            }
        }
        .onAppear { earMountedVisit = UUID() }
        .onDisappear { earMountedVisit = nil }
    }

    private var shadowingView: some View {
        let clip = shadowingClips[clipIndex % shadowingClips.count]
        let shownScope = currentShadowScope
        let shownTakeID = shadowMic.activeTake?.id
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
                            stepShadowClip(by: -1)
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
                            stepShadowClip(by: 1)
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
                Text(isRecording ? AppLanguage.localized("Recording 4s shadow clip…") : AppLanguage.localized("Tap to record your voice & compare"))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)

                Button {
                    guard let shownScope, shownScope == currentShadowScope else { return }
                    if let shownTakeID {
                        finishRecording(takeID: shownTakeID)
                    } else {
                        startRecording(expectedScope: shownScope)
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

                if hasRecordedClip, let shownURL = ownedClip?.url {
                    Button {
                        playRecordedShadow(expectedURL: shownURL)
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

    private var currentEarQuestion: EarQuestionScope? {
        guard selectedTab == 1, let earMountedVisit else { return nil }
        return EarQuestionScope(
            mountedVisit: earMountedVisit, question: earQuestionReceipt,
            pairID: minimalPairs[earIndex % minimalPairs.count].id,
            profileActivation: settings.savedWordActivation, practiceSession: settings.practiceSessionID
        )
    }

    private func advanceEarPair(expected: EarQuestionScope?, afterFeedback: Bool) {
        guard let expected, currentEarQuestion == expected,
              (earFeedback != nil) == afterFeedback else { return }
        earQuestionReceipt = UUID()
        earIndex = (earIndex + 1) % minimalPairs.count
        earTargetIsA = Bool.random()
        earFeedback = nil
        if afterFeedback {
            playCurrentEarTarget(pair: minimalPairs[earIndex])
        }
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

    private func selectLabTab(_ tab: Int) {
        guard tab != selectedTab else { return }
        if selectedTab == 2 {
            shadowVisitID = nil
            clearShadowRecording()
        }
        selectedTab = tab
        if tab == 2 && labIsMounted { shadowVisitID = UUID() }
    }

    private func stepShadowClip(by delta: Int) {
        guard currentShadowScope != nil else { return }
        let count = shadowingClips.count
        let next = (clipIndex + delta + count) % count
        guard next != clipIndex else { return }
        // Returning to the same clip index is a different recording visit.
        shadowVisitID = UUID()
        clearShadowRecording()
        clipIndex = next
    }

    private func startRecording(expectedScope: ShadowMicScope) {
        guard let request = shadowMic.beginPermission(
            expectedScope: expectedScope, currentScope: currentShadowScope
        ) else { return }
        micStatusMessage = nil
        AVAudioApplication.requestRecordPermission { granted in
            Task { @MainActor in
                self.completeShadowPermission(request, granted: granted)
            }
        }
    }

    @MainActor
    private func completeShadowPermission(_ request: ShadowMicRequest, granted: Bool) {
        switch shadowMic.resolvePermission(request, currentScope: currentShadowScope, granted: granted) {
        case .ignored:
            return
        case .denied:
            micStatusMessage = "Microphone permission is required to record your pronunciation."
        case .record(let take):
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("zabonomuz_shadow_clip-\(take.id.uuidString).m4a")
            playbackPlayer?.stop()
            playbackPlayer = nil
            AudioSessionCoordinator.shared.activate(
                category: .playAndRecord,
                mode: .default,
                options: [.defaultToSpeaker]
            ) { error in
                guard shadowMic.activeTake?.id == take.id, take.scope == currentShadowScope else {
                    _ = shadowMic.finishTake(take.id)
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                if let error {
                    _ = shadowMic.finishTake(take.id)
                    try? FileManager.default.removeItem(at: url)
                    micStatusMessage = "Could not start recording: \(error.localizedDescription)"
                    return
                }
                do {
                    let settings: [String: Any] = [
                        AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                        AVSampleRateKey: 16000,
                        AVNumberOfChannelsKey: 1,
                        AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
                    ]
                    let rec = try AVAudioRecorder(url: url, settings: settings)
                    guard rec.record(forDuration: 4.0) else {
                        rec.stop()
                        _ = shadowMic.finishTake(take.id)
                        try? FileManager.default.removeItem(at: url)
                        micStatusMessage = "Could not start recording."
                        return
                    }
                    releaseOwnedClip()
                    ownedClip = ShadowOwnedClip(scope: take.scope, url: url)
                    recorder = rec
                    recorderTimeout?.cancel()
                    recorderTimeout = Task { @MainActor in
                        do {
                            try await Task.sleep(for: .seconds(4.1))
                        } catch {
                            return
                        }
                        guard !Task.isCancelled else { return }
                        finishRecording(takeID: take.id)
                    }
                } catch {
                    _ = shadowMic.finishTake(take.id)
                    try? FileManager.default.removeItem(at: url)
                    micStatusMessage = "Could not start recording: \(error.localizedDescription)"
                }
            }
        }
    }

    private func finishRecording(takeID: UUID) {
        // A late timeout can only stop the exact recorder generation it originally armed.
        guard let finished = shadowMic.finishTake(takeID) else { return }
        recorderTimeout?.cancel()
        recorderTimeout = nil
        recorder?.stop()
        recorder = nil
        if finished.scope != currentShadowScope {
            releaseOwnedClip()
        }
    }

    private func releaseOwnedClip() {
        playbackPlayer?.stop()
        playbackPlayer = nil
        if let ownedClip {
            try? FileManager.default.removeItem(at: ownedClip.url)
        }
        ownedClip = nil
    }

    private func reconcileShadowScope() {
        let current = currentShadowScope
        if let retained = shadowMic.retainedScope, retained != current {
            clearShadowRecording()
        } else if let ownedClip, ownedClip.scope != current {
            releaseOwnedClip()
        }
    }

    private func clearShadowRecording() {
        shadowMic.invalidate()
        recorderTimeout?.cancel()
        recorderTimeout = nil
        recorder?.stop()
        recorder = nil
        releaseOwnedClip()
        micStatusMessage = nil
    }

    private func playRecordedShadow(expectedURL: URL) {
        guard hasRecordedClip, let ownedClip, ownedClip.url == expectedURL,
              ownedClip.scope == currentShadowScope else { return }
        let expectedScope = ownedClip.scope
        playbackPlayer?.stop()
        playbackPlayer = nil
        AudioSessionCoordinator.shared.activate(
            category: .playback,
            mode: .default,
            options: []
        ) { error in
            guard hasRecordedClip, let liveClip = self.ownedClip,
                  liveClip.url == expectedURL, liveClip.scope == expectedScope,
                  liveClip.scope == currentShadowScope else { return }
            if let error {
                micStatusMessage = "Playback failed: \(error.localizedDescription)"
                return
            }
            do {
                let p = try AVAudioPlayer(contentsOf: liveClip.url)
                p.play()
                playbackPlayer = p
            } catch {
                micStatusMessage = "Playback failed: \(error.localizedDescription)"
            }
        }
    }

    private func stopAllAudio() {
        labIsMounted = false
        shadowVisitID = nil
        clearShadowRecording()
        audioPlayer.stop()
        SpeechSpeaker.shared.stop()
    }
}

private struct ShadowOwnedClip {
    let scope: ShadowMicScope
    let url: URL
}

struct ShadowMicScope: Equatable, Sendable {
    let visit: UUID
    let profileReceipt: UUID
    // Same-ID restore invalidates saved routes even when the practice session is unchanged.
    let savedRoutesReceipt: UUID
    let clip: Int
}

struct ShadowMicRequest: Equatable, Sendable {
    let id = UUID()
    let scope: ShadowMicScope
}

struct ShadowMicTake: Equatable, Sendable {
    let id = UUID()
    let scope: ShadowMicScope
}

enum ShadowMicPermissionOutcome: Equatable {
    case ignored
    case denied
    case record(ShadowMicTake)
}

/// Main-actor UI uses this value for ownership; no AV or filesystem dependency.
struct ShadowMicOwnership {
    private var pending: ShadowMicRequest?
    private(set) var activeTake: ShadowMicTake?

    var retainedScope: ShadowMicScope? { activeTake?.scope ?? pending?.scope }

    mutating func beginPermission(
        expectedScope: ShadowMicScope,
        currentScope: ShadowMicScope?
    ) -> ShadowMicRequest? {
        guard expectedScope == currentScope, pending == nil, activeTake == nil else { return nil }
        let request = ShadowMicRequest(scope: expectedScope)
        pending = request
        return request
    }

    mutating func resolvePermission(
        _ request: ShadowMicRequest,
        currentScope: ShadowMicScope?,
        granted: Bool
    ) -> ShadowMicPermissionOutcome {
        guard pending == request else { return .ignored }
        pending = nil
        guard currentScope == request.scope else { return .ignored }
        guard granted else { return .denied }
        let take = ShadowMicTake(scope: request.scope)
        activeTake = take
        return .record(take)
    }

    mutating func finishTake(_ id: UUID) -> ShadowMicTake? {
        guard let activeTake, activeTake.id == id else { return nil }
        self.activeTake = nil
        return activeTake
    }

    mutating func invalidate() {
        pending = nil
        activeTake = nil
    }
}
